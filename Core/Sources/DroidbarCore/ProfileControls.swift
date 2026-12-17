import Foundation

/// A Profile's options as the Settings editor shows them: one control per common option, plus
/// "Extra options" for everything else. Options the controls do not understand are kept, in
/// order, in `extra`, so editing a Profile with controls never loses an option.
public struct ProfileControls: Sendable, Equatable {
    /// What the Profile shows.
    public enum Source: String, Sendable, CaseIterable, Identifiable {
        case screen
        case backCamera
        case frontCamera
        case audioOnly

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .screen: "Screen"
            case .backCamera: "Back camera"
            case .frontCamera: "Front camera"
            case .audioOnly: "Audio only"
            }
        }
    }

    /// `--max-size`: the longer side in pixels; nil is the device's full resolution.
    public var maxSize: Int?
    public var crop = ""
    public var orientation = ""
    public static let rotations = ["", "@0", "@90", "@180", "@270"]
    public var validFrame: Bool {
        guard Self.rotations.contains(orientation) else { return false }
        if crop.isEmpty { return true }
        let fields = crop.split(separator: ":", omittingEmptySubsequences: false)
        let values = fields.compactMap { Int32($0) }
        return fields.count == 4 && values.count == 4 && values[0] > 0 && values[1] > 0 && values[2] >= 0 && values[3] >= 0
    }
    /// `--max-fps`; nil is no cap.
    public var maxFPS: Int?
    /// `--video-bit-rate`, as typed (`8M`, `500K`); empty is scrcpy's default.
    public var bitRate: String
    /// `--video-codec`; nil is scrcpy's default, H.264.
    public var codec: String?
    /// False adds `--no-audio`.
    public var audio: Bool
    public var alwaysOnTop: Bool
    public var screenOff: Bool
    public var stayAwake: Bool
    public var showTouches: Bool
    /// `--no-control`.
    public var viewOnly: Bool
    public var fullscreen: Bool
    public var source: Source
    /// Every option the controls above do not cover, in the order it was written.
    public var extra: [String]

    public static let maxSizeChoices = [480, 720, 1080, 1440, 1920]
    public static let maxFPSChoices = [15, 30, 60, 90, 120]
    public static let codecChoices = ["h264", "h265", "av1"]

    public init(maxSize: Int? = nil, maxFPS: Int? = nil, bitRate: String = "", codec: String? = nil, audio: Bool = true,
                alwaysOnTop: Bool = false, screenOff: Bool = false, stayAwake: Bool = false, showTouches: Bool = false,
                viewOnly: Bool = false, fullscreen: Bool = false, source: Source = .screen, extra: [String] = []) {
        self.maxSize = maxSize
        self.maxFPS = maxFPS
        self.bitRate = bitRate
        self.codec = codec
        self.audio = audio
        self.alwaysOnTop = alwaysOnTop
        self.screenOff = screenOff
        self.stayAwake = stayAwake
        self.showTouches = showTouches
        self.viewOnly = viewOnly
        self.fullscreen = fullscreen
        self.source = source
        self.extra = extra
    }

    /// Reads a Profile's options. Only the long `--key=value` and `--flag` forms are understood;
    /// anything else, or a value a control cannot show, stays in `extra`.
    public init(options: [String]) {
        self.init()
        var videoSource: String?
        var facing: String?
        var rest: [String] = []
        for option in options {
            let parts = option.split(separator: "=", maxSplits: 1).map(String.init)
            let key = parts[0]
            let value = parts.count > 1 ? parts[1] : nil
            switch (key, value) {
            case let ("--crop", v?): crop = v
            case let ("--capture-orientation", v?) where Self.rotations.contains(v): orientation = v
            case let ("--max-size", v?) where Int(v).map({ $0 > 0 }) == true: maxSize = Int(v)
            case let ("--max-fps", v?) where Int(v).map({ $0 > 0 }) == true: maxFPS = Int(v)
            case let ("--video-bit-rate", v?) where !v.isEmpty: bitRate = v
            case let ("--video-codec", v?) where Self.codecChoices.contains(v): codec = v
            case ("--no-audio", nil): audio = false
            case ("--always-on-top", nil): alwaysOnTop = true
            case ("--turn-screen-off", nil): screenOff = true
            case ("--stay-awake", nil): stayAwake = true
            case ("--show-touches", nil): showTouches = true
            case ("--no-control", nil): viewOnly = true
            case ("--fullscreen", nil): fullscreen = true
            case ("--no-video", nil) where videoSource == nil: videoSource = "none"
            case let ("--video-source", v?) where videoSource == nil && (v == "camera" || v == "display"): videoSource = v
            case let ("--camera-facing", v?) where facing == nil && (v == "back" || v == "front"): facing = v
            default: rest.append(option)
            }
        }
        switch (videoSource, facing) {
        case ("none", _):
            source = .audioOnly
            if let facing { rest.append("--camera-facing=\(facing)") }
        case ("camera", "front"?): source = .frontCamera
        case ("camera", "back"?): source = .backCamera
        case ("camera", nil):
            // A camera picked another way (`--camera-id`): keep it as written.
            rest.insert("--video-source=camera", at: 0)
        case ("display", _), (nil, _):
            source = .screen
            if videoSource == "display" { rest.insert("--video-source=display", at: 0) }
            if let facing { rest.append("--camera-facing=\(facing)") }
        default:
            break
        }
        extra = rest
    }

    /// The options, controls first in a fixed order, then the extra ones.
    public var options: [String] {
        var o: [String] = []
        switch source {
        case .screen: break
        case .backCamera: o += ["--video-source=camera", "--camera-facing=back"]
        case .frontCamera: o += ["--video-source=camera", "--camera-facing=front"]
        case .audioOnly: o.append("--no-video")
        }
        if let codec { o.append("--video-codec=\(codec)") }
        if let maxSize { o.append("--max-size=\(maxSize)") }
        if let maxFPS { o.append("--max-fps=\(maxFPS)") }
        let rate = bitRate.trimmingCharacters(in: .whitespaces)
        if !rate.isEmpty { o.append("--video-bit-rate=\(rate)") }
        if !audio { o.append("--no-audio") }
        if alwaysOnTop { o.append("--always-on-top") }
        if screenOff { o.append("--turn-screen-off") }
        if stayAwake { o.append("--stay-awake") }
        if showTouches { o.append("--show-touches") }
        if viewOnly { o.append("--no-control") }
        if fullscreen { o.append("--fullscreen") }
        if !crop.isEmpty { o.append("--crop=" + crop) }
        if !orientation.isEmpty { o.append("--capture-orientation=" + orientation) }
        return o + extra
    }
}
