import Foundation
import os

/// The outcome of running a tool to completion.
public struct ProcessResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String = "", timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    /// stdout followed by stderr; adb prints some results on either.
    public var output: String { stderr.isEmpty ? stdout : stdout + "\n" + stderr }
    public var succeeded: Bool { exitCode == 0 && !timedOut }
}

/// The outcome of running a tool whose stdout is binary (`adb exec-out screencap -p`).
public struct DataProcessResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: String
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: String = "", timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var succeeded: Bool { exitCode == 0 && !timedOut }

    /// The text view of this result, for error reporting.
    public var textResult: ProcessResult {
        ProcessResult(exitCode: exitCode, stdout: succeeded ? "" : String(decoding: stdout, as: UTF8.self),
                      stderr: stderr, timedOut: timedOut)
    }
}

/// Runs a command and waits for it. Abstracted so the device logic can be tested with canned output.
public protocol CommandRunning: Sendable {
    func sendPrivateInput(_ input: Data, to executable: URL, arguments: [String]) async -> Bool
    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> ProcessResult
    /// Like `run`, but stdout is returned byte for byte.
    func runForData(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> DataProcessResult
}

extension CommandRunning {
    public func sendPrivateInput(_ input: Data, to executable: URL, arguments: [String]) async -> Bool { false }

    public func run(_ executable: URL, _ arguments: [String], timeout: Duration = .seconds(10)) async -> ProcessResult {
        await run(executable, arguments, environment: nil, timeout: timeout)
    }

    public func runForData(_ executable: URL, _ arguments: [String], timeout: Duration = .seconds(10)) async -> DataProcessResult {
        await runForData(executable, arguments, environment: nil, timeout: timeout)
    }

    /// Text runners (test fakes) answer with their text output as UTF-8.
    public func runForData(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> DataProcessResult {
        let result = await run(executable, arguments, environment: environment, timeout: timeout)
        return DataProcessResult(exitCode: result.exitCode, stdout: Data(result.stdout.utf8), stderr: result.stderr, timedOut: result.timedOut)
    }
}

/// Runs tools with stdout and stderr redirected to temporary files rather than pipes.
///
/// adb may start its server as a child process that inherits the output descriptors and keeps
/// them open for as long as it runs. With a pipe, reading to EOF would hang; with a file,
/// completion is decided by the tool's own exit, and the output is read afterwards.
public struct ProcessRunner: CommandRunning {
    public init() {}

    public func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> ProcessResult {
        let result = await runForData(executable, arguments, environment: environment, timeout: timeout)
        return ProcessResult(exitCode: result.exitCode, stdout: String(decoding: result.stdout, as: UTF8.self),
                             stderr: result.stderr, timedOut: result.timedOut)
    }

    public func runForData(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> DataProcessResult {
        if arguments.contains("--noredact") {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            if let environment { process.environment = environment }
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            let fd = pipe.fileHandleForReading.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, (try? process.run()) != nil else {
                return DataProcessResult(exitCode: -1, stdout: Data(), stderr: "Notification lookup unavailable")
            }
            let deadline = ContinuousClock.now + timeout
            var output = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let running = process.isRunning
                let count = read(fd, &buffer, buffer.count)
                if count > 0 { output.append(contentsOf: buffer.prefix(count)) }
                else if !running { break }
                else { try? await Task.sleep(for: .milliseconds(5)) }
                if Task.isCancelled || ContinuousClock.now >= deadline {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    return DataProcessResult(exitCode: -1, stdout: Data(), stderr: "", timedOut: true)
                }
            }
            return DataProcessResult(exitCode: process.terminationStatus, stdout: output, stderr: "")
        }
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("droidbar-\(UUID().uuidString)")
        let outURL = base.appendingPathExtension("out")
        let errURL = base.appendingPathExtension("err")
        defer {
            try? fm.removeItem(at: outURL)
            try? fm.removeItem(at: errURL)
        }
        guard fm.createFile(atPath: outURL.path, contents: nil),
              fm.createFile(atPath: errURL.path, contents: nil),
              let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL)
        else {
            return DataProcessResult(exitCode: -1, stdout: Data(), stderr: "could not create temporary output files")
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle

        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let status: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: -1)
                return
            }
            let pid = process.processIdentifier
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                guard process.isRunning else { return }
                timedOut.withLock { $0 = true }
                kill(pid, SIGTERM)
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
        }
        try? outHandle.close()
        try? errHandle.close()

        let stdout = (try? Data(contentsOf: outURL)) ?? Data()
        var stderr = (try? Data(contentsOf: errURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        if status == -1, stderr.isEmpty { stderr = "could not launch \(executable.path)" }
        return DataProcessResult(exitCode: status, stdout: stdout, stderr: stderr, timedOut: timedOut.withLock { $0 })
    }
}

extension ProcessRunner {
    /// Keep clipboard data out of process arguments, logs and temporary output files.
    public func sendPrivateInput(_ input: Data, to executable: URL, arguments: [String]) async -> Bool {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        guard !input.isEmpty else { return false }
        let writer = pipe.fileHandleForWriting
        let fd = writer.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              (try? process.run()) != nil else { return false }
        defer {
            try? writer.close()
            if process.isRunning { process.terminate() }
        }
        let deadline = ContinuousClock.now + .seconds(120)
        var offset = 0
        while process.isRunning && !Task.isCancelled && ContinuousClock.now < deadline {
            if offset < input.count {
                let count = input.withUnsafeBytes { bytes in
                    write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                }
                if count > 0 {
                    offset += count
                    if offset == input.count { try? writer.close() }
                    continue
                }
                if errno != EAGAIN && errno != EINTR { return false }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return offset == input.count && !process.isRunning && process.terminationStatus == 0
    }
}
