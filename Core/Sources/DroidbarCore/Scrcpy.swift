import CoreGraphics
import Foundation

/// Builds scrcpy command lines: the Profile, then the Device's overrides, then title and serial.
public enum ScrcpyArguments {
    public struct Context: Sendable {
        public var nickname: String
        /// adb's transport name for the connection to mirror (USB serial or `ip:port`).
        public var adbSerial: String
        public var recordingsFolder: String
        public var date: Date
        public var homeDirectory: String
        /// The window's starting height in pixels. Nil leaves it to scrcpy, which opens the
        /// window at the video's pixel size: small on a Retina display.
        public var windowHeight: Int?

        public init(nickname: String, adbSerial: String, recordingsFolder: String, date: Date = Date(),
                    homeDirectory: String = NSHomeDirectory(), windowHeight: Int? = nil) {
            self.windowHeight = windowHeight
            self.nickname = nickname
            self.adbSerial = adbSerial
            self.recordingsFolder = recordingsFolder
            self.date = date
            self.homeDirectory = homeDirectory
        }
    }

    public static func build(profile: Profile, overrides: MirrorOverrides, context: Context) -> [String] {
        var args = profile.options.map { expand($0, context: context) }

        // Only the overrides that are set change anything; unset ones leave the Profile's options.
        if let maxSize = overrides.maxSize { set(&args, "--max-size", value: String(maxSize)) }
        switch overrides.audio {
        case true?: remove(&args, "--no-audio")
        case false?: set(&args, "--no-audio")
        case nil: break
        }
        apply(&args, overrides.alwaysOnTop, "--always-on-top")
        apply(&args, overrides.screenOff, "--turn-screen-off", short: "-S")
        apply(&args, overrides.stayAwake, "--stay-awake", short: "-w")

        // A Profile that sizes or places the window itself, or has none, is left alone.
        let sizesWindow = args.contains {
            ["--window-height", "--window-width", "--fullscreen", "-f", "--no-window", "--no-video", "--no-video-playback"]
                .contains(String(key(of: $0)))
        }
        if let height = context.windowHeight, !sizesWindow {
            set(&args, "--window-height", value: String(height))
        }
        set(&args, "--window-title", value: context.nickname)
        remove(&args, "-s")
        set(&args, "--serial", value: context.adbSerial)
        return args
    }

    /// A switch override: true adds the flag once, false removes it (and its short form), nil
    /// leaves the Profile's options.
    static func apply(_ args: inout [String], _ value: Bool?, _ flag: String, short: String? = nil) {
        guard let value else { return }
        if let short { remove(&args, short) }
        if value { set(&args, flag) } else { remove(&args, flag) }
    }

    /// True when scrcpy opens no window (`--no-video`, `--no-window`, `-N`).
    public static func isWindowless(_ arguments: [String]) -> Bool {
        arguments.contains { ["--no-video", "--no-window", "-N"].contains(String(key(of: $0))) }
    }

    /// True when scrcpy forwards the Device's sound (no `--no-audio`).
    public static func playsAudio(_ arguments: [String]) -> Bool {
        !arguments.contains { key(of: $0) == "--no-audio" }
    }

    /// The folder a `--record=` option writes into, so it can be created first.
    public static func recordingDirectory(in arguments: [String]) -> String? {
        guard let option = arguments.first(where: { $0.hasPrefix("--record=") }) else { return nil }
        let path = String(option.dropFirst("--record=".count))
        let directory = (path as NSString).deletingLastPathComponent
        return directory.isEmpty ? nil : directory
    }

    static func expand(_ option: String, context: Context) -> String {
        guard option.contains("{") else { return option }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let recordings = expandTilde(context.recordingsFolder, home: context.homeDirectory)
        return option
            .replacingOccurrences(of: "{recordings}", with: recordings)
            .replacingOccurrences(of: "{name}", with: fileSafe(context.nickname))
            .replacingOccurrences(of: "{serial}", with: fileSafe(context.adbSerial))
            .replacingOccurrences(of: "{timestamp}", with: formatter.string(from: context.date))
    }

    static func fileSafe(_ value: String) -> String {
        String(value.map { "/:\\".contains($0) ? "-" : $0 })
    }

    /// The option name of `--key=value` or `--flag`.
    static func key(of option: String) -> Substring {
        option.split(separator: "=", maxSplits: 1).first ?? Substring(option)
    }

    static func remove(_ args: inout [String], _ key: String) {
        args.removeAll { Self.key(of: $0) == key }
    }

    /// Replaces every occurrence of `key` with one at the end.
    static func set(_ args: inout [String], _ key: String, value: String? = nil) {
        remove(&args, key)
        args.append(value.map { "\(key)=\($0)" } ?? key)
    }
}

/// A scrcpy process found running, possibly started before droidbar.
public struct RunningScrcpy: Sendable, Equatable {
    public var pid: Int32
    /// The adb serial it was started with (`--serial`/`-s`), if any.
    public var adbSerial: String?

    public init(pid: Int32, adbSerial: String?) {
        self.pid = pid
        self.adbSerial = adbSerial
    }
}

public enum ScrcpyProcessParser {
    /// The `ps` arguments whose output `parse` reads.
    public static let psArguments = ["-axww", "-o", "pid=,args="]

    /// Finds scrcpy processes in `ps -axww -o pid=,args=` output.
    public static func parse(_ output: String) -> [RunningScrcpy] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 2, let pid = Int32(tokens[0]),
                  (tokens[1] as NSString).lastPathComponent == "scrcpy"
            else { return nil }
            return RunningScrcpy(pid: pid, adbSerial: serial(in: Array(tokens.dropFirst(2))))
        }
    }

    static func serial(in args: [String]) -> String? {
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--serial=") { return String(arg.dropFirst("--serial=".count)) }
            if arg == "--serial" || arg == "-s" { return index + 1 < args.count ? args[index + 1] : nil }
            if arg.hasPrefix("-s"), !arg.hasPrefix("--"), arg.count > 2 { return String(arg.dropFirst(2)) }
            index += 1
        }
        return nil
    }
}

/// The size a Mirroring window opens at.
public enum MirrorWindow {
    /// Most of the main display's height, so a phone fills the screen top to bottom with room
    /// left for the menu bar and Dock.
    ///
    /// The value is in pixels, not points: measured with scrcpy 5.1 on a Retina display,
    /// `--window-height=1771` opens a window 885 points tall.
    public static func defaultHeight() -> Int? {
        let display = CGMainDisplayID()
        let pixels = CGDisplayCopyDisplayMode(display)?.pixelHeight ?? Int(CGDisplayBounds(display).height)
        return pixels > 0 ? Int(Double(pixels) * 0.8) : nil
    }
}

public enum CameraZoom: Int, Codable, CaseIterable, Sendable {
    case normal = 1, double = 2, five = 5
}

public enum MediaMode: String, Sendable, CaseIterable {
    case listen, output, mic, front, back, torch, zoom, cameraRecord, webcam

    public var title: String {
        switch self {
        case .listen: "Listen"
        case .output: "Move Sound to Mac"
        case .mic: "Phone Microphone"
        case .webcam: "Use as Webcam…"
        case .front: "Front Camera"
        case .back: "Back Camera"
        case .torch: "Back Camera with Torch"
        case .zoom: "Back Camera at 2×"
        case .cameraRecord: "Record Camera"
        }
    }

    /// What a Sound choice does, under its title.
    public var explanation: String? {
        switch self {
        case .listen: "Plays on the Device and on this Mac"
        case .output: "Plays on this Mac only"
        case .mic: "The Device's microphone on this Mac's speakers"
        default: nil
        }
    }

    public var options: [String] { options(zoom: .normal) }

    public func options(zoom: CameraZoom) -> [String] {
        if ![Self.listen, .output, .mic].contains(self) {
            var args = ["--video-source=camera", "--no-audio", "--camera-facing=" + (self == .front || self == .webcam ? "front" : "back")]
            if self == .webcam {
                // A normal title bar, so the window can be minimised or moved out of the way.
                args += ["--camera-ar=16:9", "--window-width=1280", "--window-height=720"]
            }
            if self == .torch { args.append("--camera-torch") }
            // Keep the legacy --mode zoom shortcut at 2×.
            let initial: CameraZoom = self == .zoom ? .double : zoom
            if initial != .normal { args.append("--camera-zoom=\(initial.rawValue)") }
            if self == .cameraRecord { args.append("--record={recordings}/{name}-camera-{timestamp}.mp4") }
            return args
        }
        return ["--no-video", "--no-window"] + (self == .listen ? ["--audio-source=playback", "--audio-dup"] : ["--audio-source=" + rawValue])
    }
}
