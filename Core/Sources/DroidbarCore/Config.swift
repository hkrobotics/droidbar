import Foundation

/// Whether a Device is a Phone or a TV. It only picks sensible defaults.
public enum Kind: String, Codable, Sendable, CaseIterable {
    case phone
    case tv

    public var label: String {
        switch self {
        case .phone: "Phone"
        case .tv: "TV"
        }
    }
}

/// Tool path overrides. A nil path means "find it".
public struct ToolPaths: Codable, Sendable, Equatable {
    public var adb: String?
    public var scrcpy: String?
    public var emulator: String?

    public init(adb: String? = nil, scrcpy: String? = nil, emulator: String? = nil) {
        self.adb = adb
        self.scrcpy = scrcpy
        self.emulator = emulator
    }
}

/// A named set of mirroring options with a purpose, shared across Devices.
///
/// Options may use placeholders: `{recordings}` (the recordings folder), `{name}` (the
/// Device nickname), `{serial}`, and `{timestamp}`.
public struct Profile: Codable, Sendable, Equatable {
    public var name: String
    public var options: [String]
    /// One line saying what the Profile is for, shown under its name in the menu.
    public var description: String?
    /// An SF Symbol name shown before its name in the menu.
    public var icon: String?

    public init(name: String, options: [String], description: String? = nil, icon: String? = nil) {
        self.name = name
        self.options = options
        self.description = description
        self.icon = icon
    }

    public static let everydayName = "Everyday"
    public static let tvName = "TV"

    /// The default Profiles, by purpose (stage 5).
    public static let defaults: [Profile] = {
        let everyday = ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M", "--no-audio", "--always-on-top"]
        return [
            Profile(name: everydayName, options: everyday,
                    description: "Sharp enough to read, light enough for Wi-Fi", icon: "rectangle.on.rectangle"),
            Profile(name: "Crisp", options: ["--video-codec=h265", "--max-fps=60", "--video-bit-rate=16M", "--no-audio", "--always-on-top"],
                    description: "Full resolution with H.265, for reading small text", icon: "text.magnifyingglass"),
            Profile(name: "Weak Wi-Fi", options: ["--max-size=720", "--max-fps=30", "--video-bit-rate=2M", "--video-buffer=50",
                                                 "--no-audio", "--always-on-top"],
                    description: "Smaller and smoother when the network struggles", icon: "wifi.exclamationmark"),
            Profile(name: "Desk", options: everyday + ["--turn-screen-off", "--stay-awake", "--power-off-on-close"],
                    description: "Device screen off while mirrored, locked again on close", icon: "moon"),
            Profile(name: "Present", options: ["--max-fps=60", "--video-bit-rate=12M", "--show-touches", "--no-control", "--stay-awake"],
                    description: "Shows touches, view only, for demos and screen sharing", icon: "hand.tap"),
            Profile(name: "Gaming", options: ["--max-size=1080", "--max-fps=60", "--video-bit-rate=12M", "--video-buffer=0",
                                             "--keyboard=uhid", "--mouse=uhid", "--gamepad=uhid"],
                    description: "Lowest latency, with keyboard, mouse and gamepad", icon: "gamecontroller"),
            Profile(name: "Watch", options: ["--max-size=1080", "--max-fps=60", "--video-bit-rate=12M", "--fullscreen"],
                    description: "Full screen with sound, for videos", icon: "play.rectangle"),
            Profile(name: "Camera", options: ["--video-source=camera", "--camera-facing=back", "--camera-size=1920x1080",
                                             "--no-audio", "--always-on-top"],
                    description: "The back camera as a window, like a webcam", icon: "camera"),
            Profile(name: "Listen", options: ["--no-video", "--audio-source=playback", "--audio-dup"],
                    description: "Device sound on this Mac, no window", icon: "headphones"),
            Profile(name: tvName, options: ["--max-size=480", "--max-fps=15", "--video-bit-rate=2M", "--keyboard=uhid",
                                           "--no-audio", "--always-on-top"],
                    description: "Small and light, with a keyboard, for TVs", icon: "tv"),
        ]
    }()

    /// The Profile a recording uses when the chosen one shows no screen (Listen, Camera).
    public var showsScreen: Bool {
        !options.contains { o in
            o == "--no-video" || o == "--no-video-playback" || o == "--video-source=camera" || o == "--no-window"
        }
    }
}

/// Per-Device mirroring overrides, applied after the Profile. Nil means "what the Profile says".
///
/// Configs written before stage 5 store `audio`, `alwaysOnTop`, `screenOff` and `stayAwake` as
/// plain booleans; they decode as set overrides, and the migration to `configVersion` 2 unsets the
/// ones that equal the old defaults.
public struct MirrorOverrides: Codable, Sendable, Equatable {
    /// Caps the longer side of the mirrored screen; nil keeps the Profile's value.
    public var maxSize: Int?
    public var audio: Bool?
    public var alwaysOnTop: Bool?
    public var screenOff: Bool?
    public var stayAwake: Bool?

    public init(maxSize: Int? = nil, audio: Bool? = nil, alwaysOnTop: Bool? = nil, screenOff: Bool? = nil, stayAwake: Bool? = nil) {
        self.maxSize = maxSize
        self.audio = audio
        self.alwaysOnTop = alwaysOnTop
        self.screenOff = screenOff
        self.stayAwake = stayAwake
    }

    /// Resolution caps offered in the menu.
    public static let maxSizeChoices = [720, 1080, 1440]

    /// The switches the menu shows as checkmarks.
    public enum Switch: String, Sendable, Codable, CaseIterable {
        case audio, alwaysOnTop, screenOff, stayAwake
    }

    public subscript(_ which: Switch) -> Bool? {
        get {
            switch which {
            case .audio: audio
            case .alwaysOnTop: alwaysOnTop
            case .screenOff: screenOff
            case .stayAwake: stayAwake
            }
        }
        set {
            switch which {
            case .audio: audio = newValue
            case .alwaysOnTop: alwaysOnTop = newValue
            case .screenOff: screenOff = newValue
            case .stayAwake: stayAwake = newValue
            }
        }
    }

    /// What the switches come to for a Profile: the override where set, else the Profile's options.
    public func effective(for profile: Profile?) -> EffectiveSwitches {
        let base = EffectiveSwitches(options: profile?.options ?? [])
        return EffectiveSwitches(audio: audio ?? base.audio, alwaysOnTop: alwaysOnTop ?? base.alwaysOnTop,
                                 screenOff: screenOff ?? base.screenOff, stayAwake: stayAwake ?? base.stayAwake)
    }

    /// A click on a switch in the menu: the override becomes the opposite of the effective value,
    /// or unset when that is what the Profile says anyway.
    public mutating func toggle(_ which: Switch, profile: Profile?) {
        let wanted = !effective(for: profile)[which]
        let profileValue = EffectiveSwitches(options: profile?.options ?? [])[which]
        self[which] = wanted == profileValue ? nil : wanted
    }
}

/// The effective state of the menu's mirroring switches.
public struct EffectiveSwitches: Codable, Sendable, Equatable {
    public var audio: Bool
    public var alwaysOnTop: Bool
    public var screenOff: Bool
    public var stayAwake: Bool

    public init(audio: Bool, alwaysOnTop: Bool, screenOff: Bool, stayAwake: Bool) {
        self.audio = audio
        self.alwaysOnTop = alwaysOnTop
        self.screenOff = screenOff
        self.stayAwake = stayAwake
    }

    /// What a Profile's options say on their own (scrcpy's defaults: audio on, the rest off).
    public init(options: [String]) {
        let keys = Set(options.map { String(ScrcpyArguments.key(of: $0)) })
        audio = !keys.contains("--no-audio")
        alwaysOnTop = keys.contains("--always-on-top")
        screenOff = keys.contains("--turn-screen-off") || keys.contains("-S")
        stayAwake = keys.contains("--stay-awake") || keys.contains("-w")
    }

    public subscript(_ which: MirrorOverrides.Switch) -> Bool {
        switch which {
        case .audio: audio
        case .alwaysOnTop: alwaysOnTop
        case .screenOff: screenOff
        case .stayAwake: stayAwake
        }
    }
}

/// An Android app remembered for a Device's "Open App" menu: its package and display name.
public struct AppRef: Codable, Sendable, Equatable, Hashable {
    public var package: String
    public var name: String

    public init(package: String, name: String) {
        self.package = package
        self.name = name
    }
}

/// Where a Custom Command appears (stage 2).
public enum CommandTarget: String, Codable, Sendable, CaseIterable {
    case devices
    case emulators
    case simulators
    case all
}

/// A shell command the user defines that appears in a Device's menu (stage 2).
public struct CustomCommand: Codable, Sendable, Equatable {
    public var name: String
    public var command: String
    public var target: CommandTarget

    public init(name: String, command: String, target: CommandTarget = .devices) {
        self.name = name
        self.command = command
        self.target = target
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        command = try c.decode(String.self, forKey: .command)
        target = try c.decodeIfPresent(CommandTarget.self, forKey: .target) ?? .devices
    }
}

/// Identifies a Device in the menu and in actions: its serial, or `pending:<ip>` for a Pending Device.
public typealias DeviceID = String

/// A Known Device (with a serial) or a Pending Device (an IP that has never Connected).
public struct DeviceConfig: Codable, Sendable, Equatable {
    /// `ro.serialno`. Absent for a Pending Device.
    public var serial: String?
    /// Empty means "show the model, or the IP".
    public var nickname: String
    public var lastIP: String?
    /// The manual Kind override; wins over the detected Kind.
    public var kind: Kind?
    public var autoConnect: Bool
    public var pinnedPort: Bool
    /// The default Profile's name; nil means Everyday for a Phone and TV for a TV.
    public var profile: String?
    public var overrides: MirrorOverrides
    /// Extra Port Reverses for this Device (stage 2).
    public var portReverses: [Int]
    /// Remembered from the last connection, so a disconnected Device keeps its name and Kind.
    public var model: String?
    public var detectedKind: Kind?
    public var lastUsed: Date?
    /// Notification Mirroring: show the Device's notifications on this Mac. Off by default.
    public var mutedPackages: [String] = []
    public var cameraZoom: CameraZoom = .normal
    public var everyday30: Bool = false
    public var notifications: Bool
    /// Apps pinned to the top of "Open App".
    public var pinnedApps: [AppRef]
    /// Apps opened in App Windows, most recent first.
    public var recentApps: [AppRef]
    public var extra: [String: JSONValue]

    public init(serial: String? = nil, nickname: String = "", lastIP: String? = nil, kind: Kind? = nil,
                autoConnect: Bool = true, pinnedPort: Bool = false, profile: String? = nil,
                overrides: MirrorOverrides = MirrorOverrides(), portReverses: [Int] = [],
                model: String? = nil, detectedKind: Kind? = nil, lastUsed: Date? = nil) {
        self.serial = serial
        self.nickname = nickname
        self.lastIP = lastIP
        self.kind = kind
        self.autoConnect = autoConnect
        self.pinnedPort = pinnedPort
        self.profile = profile
        self.overrides = overrides
        self.portReverses = portReverses
        self.model = model
        self.detectedKind = detectedKind
        self.lastUsed = lastUsed
        self.notifications = false
        self.pinnedApps = []
        self.recentApps = []
        self.extra = [:]
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case serial, nickname, lastIP, kind, autoConnect, pinnedPort, profile, overrides, portReverses
        case model, detectedKind, lastUsed, mutedPackages, everyday30, cameraZoom, notifications, pinnedApps, recentApps
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serial = try c.decodeIfPresent(String.self, forKey: .serial)
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname) ?? ""
        lastIP = try c.decodeIfPresent(String.self, forKey: .lastIP)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind)
        autoConnect = try c.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? true
        pinnedPort = try c.decodeIfPresent(Bool.self, forKey: .pinnedPort) ?? false
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        overrides = try c.decodeIfPresent(MirrorOverrides.self, forKey: .overrides) ?? MirrorOverrides()
        portReverses = try c.decodeIfPresent([Int].self, forKey: .portReverses) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model)
        detectedKind = try c.decodeIfPresent(Kind.self, forKey: .detectedKind)
        lastUsed = try c.decodeIfPresent(Date.self, forKey: .lastUsed)
        mutedPackages = try c.decodeIfPresent([String].self, forKey: .mutedPackages) ?? []
        cameraZoom = try c.decodeIfPresent(CameraZoom.self, forKey: .cameraZoom) ?? .normal
        everyday30 = try c.decodeIfPresent(Bool.self, forKey: .everyday30) ?? false
        notifications = try c.decodeIfPresent(Bool.self, forKey: .notifications) ?? false
        pinnedApps = try c.decodeIfPresent([AppRef].self, forKey: .pinnedApps) ?? []
        recentApps = try c.decodeIfPresent([AppRef].self, forKey: .recentApps) ?? []
        extra = try decodeUnknownKeys(from: decoder, known: CodingKeys.self)
        if serial == nil, lastIP == nil {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "a device needs a serial or a lastIP"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try encodeUnknownKeys(extra, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(serial, forKey: .serial)
        try c.encode(nickname, forKey: .nickname)
        try c.encodeIfPresent(lastIP, forKey: .lastIP)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encode(autoConnect, forKey: .autoConnect)
        try c.encode(pinnedPort, forKey: .pinnedPort)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encode(overrides, forKey: .overrides)
        try c.encode(portReverses, forKey: .portReverses)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(detectedKind, forKey: .detectedKind)
        try c.encodeIfPresent(lastUsed, forKey: .lastUsed)
        if mutedPackages != [] { try c.encode(mutedPackages, forKey: .mutedPackages) }
        if cameraZoom != .normal { try c.encode(cameraZoom, forKey: .cameraZoom) }
        if everyday30 { try c.encode(true, forKey: .everyday30) }
        if notifications { try c.encode(notifications, forKey: .notifications) }
        if !pinnedApps.isEmpty { try c.encode(pinnedApps, forKey: .pinnedApps) }
        if !recentApps.isEmpty { try c.encode(recentApps, forKey: .recentApps) }
    }

    public var isPending: Bool { serial == nil }

    public var id: DeviceID { serial ?? "pending:\(lastIP ?? "")" }

    public var effectiveKind: Kind { kind ?? detectedKind ?? .phone }

    public var displayName: String {
        if !nickname.isEmpty { return nickname }
        return model ?? lastIP ?? serial ?? "Device"
    }
}

/// The whole config file (`~/.config/droidbar/config.json`).
public struct Config: Codable, Sendable, Equatable {
    public var tools: ToolPaths
    public var recordingsFolder: String
    public var profiles: [Profile]
    public var devices: [DeviceConfig]
    /// The shared Port Reverse list (stage 2). Empty by default.
    public var portReverses: [Int]
    public var customCommands: [CustomCommand]
    /// The config format; nil in files written before stage 5. See `migrated()`.
    public var configVersion: Int?
    /// The density of an App Window's virtual screen; nil means `AppWindow.defaultDPI`.
    public var appWindowDPI: Int?
    public var extra: [String: JSONValue]

    /// The format this build writes.
    public static let currentVersion = 2

    public init(tools: ToolPaths = ToolPaths(), recordingsFolder: String = Config.defaultRecordingsFolder,
                profiles: [Profile] = Profile.defaults, devices: [DeviceConfig] = [],
                portReverses: [Int] = [], customCommands: [CustomCommand] = [],
                configVersion: Int? = Config.currentVersion) {
        self.tools = tools
        self.recordingsFolder = recordingsFolder
        self.profiles = profiles
        self.devices = devices
        self.portReverses = portReverses
        self.customCommands = customCommands
        self.configVersion = configVersion
        self.appWindowDPI = nil
        self.extra = [:]
    }

    public static let defaultRecordingsFolder = "~/Movies/Droidbar"

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tools, recordingsFolder, profiles, devices, portReverses, customCommands, configVersion, appWindowDPI
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tools = try c.decodeIfPresent(ToolPaths.self, forKey: .tools) ?? ToolPaths()
        recordingsFolder = try c.decodeIfPresent(String.self, forKey: .recordingsFolder) ?? Config.defaultRecordingsFolder
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? Profile.defaults
        devices = try c.decodeIfPresent([DeviceConfig].self, forKey: .devices) ?? []
        portReverses = try c.decodeIfPresent([Int].self, forKey: .portReverses) ?? []
        customCommands = try c.decodeIfPresent([CustomCommand].self, forKey: .customCommands) ?? []
        configVersion = try c.decodeIfPresent(Int.self, forKey: .configVersion)
        appWindowDPI = try c.decodeIfPresent(Int.self, forKey: .appWindowDPI)
        extra = try decodeUnknownKeys(from: decoder, known: CodingKeys.self)
    }

    public func encode(to encoder: any Encoder) throws {
        try encodeUnknownKeys(extra, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tools, forKey: .tools)
        try c.encode(recordingsFolder, forKey: .recordingsFolder)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(devices, forKey: .devices)
        try c.encode(portReverses, forKey: .portReverses)
        try c.encode(customCommands, forKey: .customCommands)
        try c.encodeIfPresent(configVersion, forKey: .configVersion)
        try c.encodeIfPresent(appWindowDPI, forKey: .appWindowDPI)
    }

    // MARK: Queries

    public func device(_ id: DeviceID) -> DeviceConfig? {
        devices.first { $0.id == id }
    }

    public func profile(named name: String) -> Profile? {
        profiles.first { $0.name == name }
    }

    /// The default Profile for a Device: its own choice if it still exists, else Everyday for a
    /// Phone and TV for a TV, else the first Profile.
    public func defaultProfile(for device: DeviceConfig) -> Profile? {
        if let name = device.profile, let p = profile(named: name) { return p }
        let byKind = device.effectiveKind == .tv ? Profile.tvName : Profile.everydayName
        return profile(named: byKind) ?? profiles.first
    }

    /// The Profile used for emulators and as a fallback: Everyday, else the first Profile.
    public var everydayProfile: Profile? {
        profile(named: Profile.everydayName) ?? profiles.first
    }

    // MARK: Changes

    /// Mutates the Device with `id`, if it exists.
    public mutating func updateDevice(_ id: DeviceID, _ change: (inout DeviceConfig) -> Void) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        change(&devices[index])
    }

    /// Saves a Pending Device for `ip`, unless a Device already has that IP. Returns its ID.
    @discardableResult
    public mutating func addPendingDevice(ip: String) -> DeviceID {
        if let existing = devices.first(where: { $0.lastIP == ip }) { return existing.id }
        let device = DeviceConfig(lastIP: ip)
        devices.append(device)
        return device.id
    }

    /// Removes a Device and everything remembered about it.
    public mutating func forget(_ id: DeviceID) {
        devices.removeAll { $0.id == id }
    }

    /// Records that the Device with `serial` is Connected, reached at `ip` when known.
    ///
    /// - A Known Device with this serial is updated, and a Pending Device with the same IP is
    ///   merged into it (the Known Device's settings win; a Pending nickname fills an empty one).
    /// - Otherwise a Pending Device with this IP becomes the Known Device.
    /// - Otherwise a new Known Device is added.
    public mutating func recordConnection(serial: String, ip: String?, model: String?, detectedKind: Kind?) {
        let pendingIndex = ip.flatMap { ip in devices.firstIndex { $0.isPending && $0.lastIP == ip } }

        if let knownIndex = devices.firstIndex(where: { $0.serial == serial }) {
            var known = devices[knownIndex]
            if let ip { known.lastIP = ip }
            if let model { known.model = model }
            if let detectedKind { known.detectedKind = detectedKind }
            if let pendingIndex {
                let pending = devices[pendingIndex]
                if known.nickname.isEmpty { known.nickname = pending.nickname }
                if known.lastUsed == nil { known.lastUsed = pending.lastUsed }
                known.extra.merge(pending.extra) { mine, _ in mine }
            }
            devices[knownIndex] = known
            if let pendingIndex { devices.remove(at: pendingIndex) }
        } else if let pendingIndex {
            devices[pendingIndex].serial = serial
            if let model { devices[pendingIndex].model = model }
            if let detectedKind { devices[pendingIndex].detectedKind = detectedKind }
        } else {
            devices.append(DeviceConfig(serial: serial, lastIP: ip, model: model, detectedKind: detectedKind))
        }
    }
}
