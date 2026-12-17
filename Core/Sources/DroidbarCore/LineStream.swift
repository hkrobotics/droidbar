import Foundation
import os

/// A long-running child process whose standard output is read line by line, for
/// `adb logcat` streams. Lines arrive as an `AsyncStream` that ends when the process exits.
///
/// The stream ends on the process's own exit, not on end of file: adb may start its server as a
/// child that inherits the pipe and keeps it open long after `logcat` is gone (see `ProcessRunner`).
/// `stop()` (or dropping the stream) sends SIGTERM, and SIGKILL a second later if needed, so a
/// stopped stream never leaves its process behind.
public final class LineStream: Sendable {
    public let lines: AsyncStream<String>
    private let state: OSAllocatedUnfairLock<State>
    /// Kept so the process object lives as long as the stream; only touched in `init`.
    private let process: Process

    private struct State {
        var pid: pid_t = 0
        var running = false
        var buffer = Data()
    }

    /// Starts `executable`. Throws when it cannot be launched.
    public init(_ executable: URL, arguments: [String], environment: [String: String]? = nil) throws {
        let state = OSAllocatedUnfairLock(initialState: State())
        self.state = state
        let (lines, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(500))
        self.lines = lines

        let process = Process()
        self.process = process
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let reader = pipe.fileHandleForReading

        @Sendable func emit(_ chunk: Data, final: Bool) {
            let complete: [String] = state.withLock { s in
                s.buffer.append(chunk)
                var out: [String] = []
                while let newline = s.buffer.firstIndex(of: 0x0A) {
                    out.append(String(decoding: s.buffer[s.buffer.startIndex..<newline], as: UTF8.self))
                    s.buffer.removeSubrange(s.buffer.startIndex...newline)
                }
                if final, !s.buffer.isEmpty {
                    out.append(String(decoding: s.buffer, as: UTF8.self))
                    s.buffer.removeAll()
                }
                return out
            }
            for line in complete {
                continuation.yield(line.hasSuffix("\r") ? String(line.dropLast()) : line)
            }
        }

        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty { emit(data, final: false) }
        }
        process.terminationHandler = { _ in
            reader.readabilityHandler = nil
            // Whatever is already in the pipe, without waiting for an end of file that may not come.
            var flags = fcntl(reader.fileDescriptor, F_GETFL)
            flags |= O_NONBLOCK
            _ = fcntl(reader.fileDescriptor, F_SETFL, flags)
            var bytes = [UInt8](repeating: 0, count: 65536)
            var rest = Data()
            while true {
                let n = read(reader.fileDescriptor, &bytes, bytes.count)
                guard n > 0 else { break }
                rest.append(contentsOf: bytes[0..<n])
            }
            emit(rest, final: true)
            try? reader.close()
            state.withLock { $0.running = false }
            continuation.finish()
        }
        try process.run()
        try? pipe.fileHandleForWriting.close()
        let pid = process.processIdentifier
        state.withLock {
            $0.pid = pid
            $0.running = true
        }
        continuation.onTermination = { [weak self] _ in self?.stop() }
    }

    public var isRunning: Bool { state.withLock { $0.running } }

    /// Ends the process: SIGTERM, then SIGKILL after a second if it is still there.
    public func stop() {
        let pid: pid_t? = state.withLock { $0.running && $0.pid > 0 ? $0.pid : nil }
        guard let pid else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [state] in
            if state.withLock({ $0.running && $0.pid == pid }) { kill(pid, SIGKILL) }
        }
    }

    deinit {
        stop()
    }
}
