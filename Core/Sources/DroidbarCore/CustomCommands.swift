import Foundation

/// What a Custom Command runs against.
public enum CommandSubject: Hashable, Sendable, Codable {
    case device(DeviceID)
    /// An Android emulator, by AVD name.
    case emulator(String)
    /// An iOS simulator, by UDID.
    case simulator(String)
}

extension CommandTarget {
    public func matches(_ subject: CommandSubject) -> Bool {
        switch (self, subject) {
        case (.all, _), (.devices, .device), (.emulators, .emulator), (.simulators, .simulator): true
        default: false
        }
    }
}

extension CustomCommand {
    /// Indices into `commands` of the ones shown for `subject`, in config order.
    public static func matching(_ commands: [CustomCommand], _ subject: CommandSubject) -> [Int] {
        commands.indices.filter { commands[$0].target.matches(subject) }
    }
}

/// The values a Custom Command's placeholders are filled with. Missing values become `''`.
public struct CommandContext: Sendable, Equatable {
    /// The adb address to pass to `-s` (`{serial}`, `ANDROID_SERIAL`).
    public var serial: String?
    public var ip: String?
    public var name: String?
    public var udid: String?

    public init(serial: String? = nil, ip: String? = nil, name: String? = nil, udid: String? = nil) {
        self.serial = serial
        self.ip = ip
        self.name = name
        self.udid = udid
    }
}

public enum CustomCommandRunner {
    public static let shell = URL(fileURLWithPath: "/bin/zsh")
    public static let timeout: Duration = .seconds(60)

    /// Replaces `{serial}`, `{ip}`, `{name}` and `{udid}` with shell-quoted values, in one pass so a
    /// value that itself contains a placeholder is never expanded again. Placeholders are inserted
    /// already quoted, so the command should not quote them again.
    public static func expand(_ command: String, context: CommandContext) -> String {
        command.replacing(/\{(serial|ip|name|udid)\}/) { match in
            let value: String? = switch match.output.1 {
            case "serial": context.serial
            case "ip": context.ip
            case "name": context.name
            default: context.udid
            }
            return shellQuote(value ?? "")
        }
    }

    /// Single-quotes `value` for zsh and sh.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `zsh -lc <command>`: a login shell, so the user's PATH from `.zprofile` applies.
    public static func arguments(_ command: String, context: CommandContext) -> [String] {
        ["-lc", expand(command, context: context)]
    }

    /// The inherited environment plus `ADB` and `ANDROID_SERIAL`.
    public static func environment(base: [String: String], adb: String?, context: CommandContext) -> [String: String] {
        var env = base
        if let adb { env["ADB"] = adb }
        if let serial = context.serial, !serial.isEmpty { env["ANDROID_SERIAL"] = serial } else { env["ANDROID_SERIAL"] = nil }
        return env
    }

    /// The last few lines of a failed command's error output (or its stdout if stderr is empty).
    public static func failureDetail(_ result: ProcessResult, maxLines: Int = 6, maxCharacters: Int = 400,
                                     timeout: Duration = CustomCommandRunner.timeout) -> String {
        if result.timedOut { return "Timed out after \(timeout.components.seconds) seconds" }
        let source = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result.stdout : result.stderr
        let lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var tail = lines.suffix(maxLines).joined(separator: "\n")
        if tail.count > maxCharacters { tail = "…" + tail.suffix(maxCharacters - 1) }
        return tail.isEmpty ? "Exited with status \(result.exitCode)" : tail
    }
}

/// What running a Custom Command came to, for the app to show.
public struct CustomCommandOutcome: Sendable, Equatable {
    public var name: String
    public var succeeded: Bool
    /// The tail of the error output when it failed.
    public var detail: String

    public init(name: String, succeeded: Bool, detail: String) {
        self.name = name
        self.succeeded = succeeded
        self.detail = detail
    }
}
