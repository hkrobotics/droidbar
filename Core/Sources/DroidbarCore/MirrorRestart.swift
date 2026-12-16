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
public struct MirrorRestartPolicy: Sendable, Equatable {
    public var maxAttempts: Int
    /// A session that ran at least this long counts as healthy: the attempt count starts over.
    public var stableAfter: Duration
    /// The delay before attempt 1; it doubles for each later attempt.
    public var baseDelay: Duration

    public init(maxAttempts: Int = 3, stableAfter: Duration = .seconds(30), baseDelay: Duration = .seconds(1)) {
        self.maxAttempts = maxAttempts
        self.stableAfter = stableAfter
        self.baseDelay = baseDelay
    }

    public enum Decision: Sendable, Equatable {
        /// Leave it ended (clean exit, stopped by the user, or not ours to restart).
        case stay
        /// Start it again after `delay`; `attempt` counts from 1.
        case restart(attempt: Int, delay: Duration)
        /// It failed again after `maxAttempts` restarts.
        case giveUp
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
    public func decide(exitStatus: Int32?, stoppedByUser: Bool, isRecording: Bool,
                       previousAttempts: Int, ranFor: Duration) -> Decision {
        guard !stoppedByUser, !isRecording, Self.isFailure(exitStatus) else { return .stay }
        let attemptsSoFar = ranFor >= stableAfter ? 0 : previousAttempts
        guard attemptsSoFar < maxAttempts else { return .giveUp }
        let attempt = attemptsSoFar + 1
        return .restart(attempt: attempt, delay: baseDelay * (1 << (attempt - 1)))
    }
}
