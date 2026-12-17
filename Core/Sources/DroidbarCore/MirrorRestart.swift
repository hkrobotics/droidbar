import Foundation

/// Decides whether a Mirroring session that ended should be started again (stage 3).
///
/// What scrcpy 5.1 returns, observed with an emulator:
/// - SIGTERM (droidbar's Stop Mirroring, `kill -TERM`): exit status 0. SDL turns SIGTERM and
///   SIGINT into the same quit event as closing the window, so closing the window is 0 too, and
///   a recording is finalized. scrcpy only sees the quit when its event loop next wakes: at once
///   while the screen changes, but up to tens of seconds later on an idle screen.
/// - The Device going away (`adb emu kill` while mirroring): exit status 2 (scrcpy's
///   "disconnected" code).
/// - Failing to start (no such Device, connection refused): exit status 1.
/// - Killed by an uncatchable or external signal: the watcher reports 128 + signal number.
///
/// So: 0 never restarts; 1 and 2 restart; a crash signal (SIGSEGV, SIGABRT, SIGBUS…) restarts;
/// SIGKILL, SIGTERM, SIGINT and SIGHUP mean someone outside stopped it, which does not.
///
/// Stage 5: a session the user started that fails within `immediateFailure` with status 1, or
/// with an error from the scrcpy server in its log, means the Profile cannot work on this Device
/// (no H.265 or AV1 encoder, no such camera…). Starting it again would fail the same way, so it is
/// not restarted. Measured with scrcpy 5.1 on Android 13: `--video-codec=av1` without an AV1
/// encoder exits 1 after about 2 s; `--camera-id=9` exits 2 after about 1 s, with
/// `[server] ERROR: Camera with id 9 not found`.
public struct MirrorRestartPolicy: Sendable, Equatable {
    public var maxAttempts: Int
    /// A session that ran at least this long counts as healthy: the attempt count starts over.
    public var stableAfter: Duration
    /// The delay before attempt 1; it doubles for each later attempt.
    public var baseDelay: Duration

    /// A first session that fails sooner than this, as described above, is not restarted.
    public var immediateFailure: Duration

    public init(maxAttempts: Int = 3, stableAfter: Duration = .seconds(30), baseDelay: Duration = .seconds(1),
                immediateFailure: Duration = .seconds(4)) {
        self.maxAttempts = maxAttempts
        self.stableAfter = stableAfter
        self.baseDelay = baseDelay
        self.immediateFailure = immediateFailure
    }

    public enum Decision: Sendable, Equatable {
        /// Leave it ended (clean exit, stopped by the user, or not ours to restart).
        case stay
        /// Start it again after `delay`; `attempt` counts from 1.
        case restart(attempt: Int, delay: Duration)
        /// It failed again after `maxAttempts` restarts.
        case giveUp
        /// It failed as soon as it started, so it cannot work as asked: not restarted.
        case failedToStart
    }

    /// Signals that mean the process was stopped on purpose from outside.
    static let deliberateSignals: Set<Int32> = [SIGTERM, SIGINT, SIGKILL, SIGHUP]

    /// True when an exit status means scrcpy failed rather than being closed. Nil (a process
    /// droidbar did not start, so its status is unknown) is not a failure.
    public static func isFailure(_ status: Int32?) -> Bool {
        guard let status, status != 0 else { return false }
        if status > 128 { return !deliberateSignals.contains(status - 128) }
        return true
    }

    /// - Parameters:
    ///   - exitStatus: the exit status, or 128 + signal; nil when unknown.
    ///   - stoppedByUser: Stop Mirroring (or Stop All) was chosen for this session.
    ///   - isRecording: recordings are never restarted, so a failed one is not silently split into
    ///     several files.
    ///   - previousAttempts: restarts already made in this run of failures (0 for a session the
    ///     user started).
    ///   - ranFor: how long the session that just ended ran.
    ///   - serverError: scrcpy's log for the session has an error from the server on the Device.
    public func decide(exitStatus: Int32?, stoppedByUser: Bool, isRecording: Bool,
                       previousAttempts: Int, ranFor: Duration, serverError: Bool = false) -> Decision {
        guard !stoppedByUser, Self.isFailure(exitStatus) else { return .stay }
        if previousAttempts == 0, ranFor < immediateFailure, exitStatus == 1 || serverError {
            return .failedToStart
        }
        guard !isRecording else { return .stay }
        let attemptsSoFar = ranFor >= stableAfter ? 0 : previousAttempts
        guard attemptsSoFar < maxAttempts else { return .giveUp }
        let attempt = attemptsSoFar + 1
        return .restart(attempt: attempt, delay: baseDelay * (1 << (attempt - 1)))
    }
}

/// Why scrcpy failed, read from the end of its log, in a few words for the menu.
public enum ScrcpyFailure {
    /// The first error from the scrcpy server (on the Device), else the first error from scrcpy
    /// itself, made short. Nil when the log has none.
    public static func reason(fromLog log: String) -> String? {
        let lines = log.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let server = lines.compactMap { line -> String? in
            guard line.hasPrefix("[server] ERROR:") else { return nil }
            let text = line.dropFirst("[server] ERROR:".count).trimmingCharacters(in: .whitespaces)
            return text.hasPrefix("Exception on thread") ? nil : text
        }
        if let first = server.first { return shorten(first) }
        let local = lines.compactMap { line -> String? in
            guard line.hasPrefix("ERROR:") else { return nil }
            return line.dropFirst("ERROR:".count).trimmingCharacters(in: .whitespaces)
        }
        // These only say that the connection ended, not why.
        let generic = ["Server connection failed", "Demuxer", "Could not retrieve device information", "\"adb reverse"]
        return local.first { text in !generic.contains { text.hasPrefix($0) } }.map(shorten)
    }

    /// True when the log has an error from the scrcpy server, which means the Device refused what
    /// was asked (an encoder, a camera, an option it does not support).
    public static func hasServerError(_ log: String) -> Bool {
        log.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("[server] ERROR:") }
    }

    static func shorten(_ text: String) -> String {
        // "Could not create default video encoder for av1" says what is missing.
        if let codec = text.firstMatch(of: /(?i)could not create (?:default )?video encoder for (\w+)/)?.1 {
            return "the device has no \(codec.uppercased() == "H265" ? "H.265" : codec.uppercased()) video encoder"
        }
        if let codec = text.firstMatch(of: /(?i)could not create (?:default )?audio encoder for (\w+)/)?.1 {
            return "the device has no \(codec.uppercased()) audio encoder"
        }
        if text.localizedCaseInsensitiveContains("camera"), text.localizedCaseInsensitiveContains("not found") {
            return text.prefix(1).lowercased() + text.dropFirst()
        }
        let limit = 90
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}
