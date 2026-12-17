import Foundation

/// An Android target of a screenshot, recording or Mirroring session: a Device, or a running
/// emulator by AVD name.
public enum AndroidTarget: Hashable, Sendable, Codable {
    case device(DeviceID)
    case emulator(String)
}

// MARK: Recording

public enum RecordingPath {
    /// `<recordings folder>/<name>-<yyyyMMdd-HHmmss>.mp4`, with `~` expanded and characters that
    /// cannot be in a file name replaced.
    public static func make(folder: String, name: String, date: Date = Date(), homeDirectory: String = NSHomeDirectory(),
                            timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var base = expandTilde(folder, home: homeDirectory)
        while base.count > 1, base.hasSuffix("/") { base.removeLast() }
        let safeName = ScrcpyArguments.fileSafe(name.trimmingCharacters(in: .whitespacesAndNewlines))
        return base + "/" + (safeName.isEmpty ? "recording" : safeName) + "-" + formatter.string(from: date) + ".mp4"
    }

    /// The path a scrcpy command line records to, if it records.
    public static func recordedFile(in arguments: [String]) -> String? {
        for (index, arg) in arguments.enumerated() {
            if arg.hasPrefix("--record=") { return String(arg.dropFirst("--record=".count)) }
            if arg == "--record" || arg == "-r" { return index + 1 < arguments.count ? arguments[index + 1] : nil }
        }
        return nil
    }
}

extension ScrcpyArguments {
    /// A recording: the Profile and overrides as for Mirroring, plus `--record=<path>` (any
    /// recording option already in the Profile is replaced).
    public static func buildRecording(profile: Profile, overrides: MirrorOverrides, context: Context, path: String) -> [String] {
        var args = build(profile: profile, overrides: overrides, context: context)
        args.removeAll { key(of: $0) == "--record" || $0 == "-r" }
        args.append("--record=\(path)")
        return args
    }
}

// MARK: Screenshots

public enum Screenshot {
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// True when `data` starts with the PNG signature.
    public static func isPNG(_ data: Data) -> Bool {
        data.count > pngSignature.count && data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }

    public static func arguments(adbSerial: String) -> [String] {
        ["-s", adbSerial, "exec-out", "screencap", "-p"]
    }
}

public enum ScreenshotError: Error, Sendable, Equatable, CustomStringConvertible {
    case notConnected(String)
    case noAdb
    case failed(String)
    case notPNG

    public var description: String {
        switch self {
        case let .notConnected(name): "\(name) is not connected"
        case .noAdb: "Screenshots need adb"
        case let .failed(detail): detail
        case .notPNG: "The device did not return a PNG image"
        }
    }
}

// MARK: Installing APKs

/// A Connected Device or running emulator an APK can be installed on.
public struct InstallTarget: Sendable, Equatable {
    public var name: String
    public var adbSerial: String

    public init(name: String, adbSerial: String) {
        self.name = name
        self.adbSerial = adbSerial
    }
}

public enum ApkInstall {
    public static let timeout: Duration = .seconds(180)

    public enum Choice: Sendable, Equatable {
        case none
        case one(InstallTarget)
        /// More than one: the user picks.
        case choose([InstallTarget])
    }

    /// Connected Devices (including ones adb sees that are not remembered yet), then running
    /// emulators. Unauthorized and offline connections are left out.
    public static func targets(in snapshot: Snapshot) -> [InstallTarget] {
        let devices = snapshot.devices.compactMap { row -> InstallTarget? in
            guard row.status.isConnected, let serial = row.adbSerial else { return nil }
            return InstallTarget(name: row.name, adbSerial: serial)
        }
        let emulators = snapshot.emulators.compactMap { row -> InstallTarget? in
            guard row.status == .running, let serial = row.adbSerial else { return nil }
            return InstallTarget(name: row.name, adbSerial: serial)
        }
        return devices + emulators
    }

    public static func choose(in snapshot: Snapshot) -> Choice {
        let all = targets(in: snapshot)
        switch all.count {
        case 0: return .none
        case 1: return .one(all[0])
        default: return .choose(all)
        }
    }

    /// The dropped files that are APKs.
    public static func apks(_ paths: [String]) -> [String] {
        paths.filter { ($0 as NSString).pathExtension.lowercased() == "apk" }
    }

    public static func arguments(adbSerial: String, path: String) -> [String] {
        ["-s", adbSerial, "install", "-r", path]
    }

    /// adb exits non-zero on failure in current versions; older ones print `Failure [...]` and exit 0.
    public static func succeeded(_ result: ProcessResult) -> Bool {
        result.succeeded && !result.output.contains("Failure")
    }
}

/// What installing an APK came to, for the app to show.
public struct InstallOutcome: Sendable, Equatable {
    public var apkName: String
    public var targetName: String
    public var succeeded: Bool
    /// The tail of adb's output when it failed.
    public var detail: String

    public init(apkName: String, targetName: String, succeeded: Bool, detail: String) {
        self.apkName = apkName
        self.targetName = targetName
        self.succeeded = succeeded
        self.detail = detail
    }
}

extension Profile {
    func backgroundRecording(seconds: Int?) -> Profile {
        var result = self
        result.options.removeAll { ["--time-limit", "--no-window", "--no-playback", "--window-height", "--window-width"].contains(String(ScrcpyArguments.key(of: $0))) }
        result.options += ["--no-window", "--no-playback"]
        if let seconds { result.options.append("--time-limit=" + String(seconds)) }
        return result
    }
}
