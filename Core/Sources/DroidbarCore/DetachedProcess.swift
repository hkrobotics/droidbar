import Foundation
import os

public enum DetachedProcessError: Error, CustomStringConvertible {
    case spawnFailed(path: String, errno: Int32)

    public var description: String {
        switch self {
        case let .spawnFailed(path, code):
            "could not start \(path): \(String(cString: strerror(code)))"
        }
    }
}

/// Starts long-running tools (scrcpy) that must outlive droidbar and are never waited on.
public enum DetachedProcess {
    /// Spawns `executable` in its own session, with stdin from /dev/null and output appended to
    /// `logFile` (or discarded), and default signal handling. No other descriptors of this process
    /// are inherited.
    public static func spawn(_ executable: URL, arguments: [String], environment: [String: String], logFile: URL?) throws -> pid_t {
        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        let logPath = logFile?.path ?? "/dev/null"
        posix_spawn_file_actions_addopen(&fileActions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&fileActions, 1, 2)

        var attributes: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Default signal handling and an empty mask: dispositions are otherwise inherited, and a
        // scrcpy that inherits an ignored SIGTERM cannot be stopped gracefully (SDL only installs
        // its quit handler over a default disposition), so a recording would never be finalized.
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable.path, &fileActions, &attributes, argv, envp)
        guard result == 0 else { throw DetachedProcessError.spawnFailed(path: executable.path, errno: result) }
        return pid
    }

    public static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}

/// Calls back once when a process exits, whether or not it is our child. Children are reaped.
public final class ProcessExitWatcher: Sendable {
    private let sources = OSAllocatedUnfairLock<[pid_t: any DispatchSourceProcess]>(initialState: [:])
    private let queue = DispatchQueue(label: "droidbar.process-exit")

    public init() {}

    /// `handler` receives the exit status when the process was our child, otherwise nil.
    public func watch(_ pid: pid_t, handler: @escaping @Sendable (Int32?) -> Void) {
        let fired = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable () -> Void = { [weak self] in
            let first = fired.withLock { done -> Bool in
                defer { done = true }
                return !done
            }
            guard first else { return }
            var status: Int32 = 0
            let reaped = waitpid(pid, &status, WNOHANG) == pid
            let source = self?.sources.withLock { $0.removeValue(forKey: pid) }
            source?.cancel()
            handler(reaped ? Self.exitCode(status) : nil)
        }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler(handler: finish)
        sources.withLock { $0[pid] = source }
        source.resume()
        // The process may have exited before the source was registered.
        queue.async {
            if !DetachedProcess.isAlive(pid) || Self.isZombie(pid) { finish() }
        }
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// True when `pid` is our child and has exited but not been reaped. Does not reap it.
    private static func isZombie(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }
}
