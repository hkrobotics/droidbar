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

/// A named set of mirroring options, shared across Devices.
///
/// Options may use placeholders: `{recordings}` (the recordings folder), `{name}` (the
/// Device nickname), `{serial}`, and `{timestamp}`.
public struct Profile: Codable, Sendable, Equatable {
    public var name: String
    public var options: [String]

    public init(name: String, options: [String]) {
        self.name = name
        self.options = options
    }

    public static let balancedName = "Balanced"
    public static let tvName = "TV"

    public static let defaults: [Profile] = {
        let balanced = ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M"]
        return [
            Profile(name: balancedName, options: balanced),
            Profile(name: "Sharp", options: ["--max-fps=60", "--video-bit-rate=16M"]),
            Profile(name: "Light", options: ["--max-size=720", "--max-fps=30", "--video-bit-rate=2M"]),
            Profile(name: tvName, options: ["--max-size=480", "--max-fps=15", "--video-bit-rate=2M", "--keyboard=uhid"]),
            Profile(name: "Screen off", options: balanced + ["--turn-screen-off", "--stay-awake"]),
            Profile(name: "Record", options: balanced + ["--record={recordings}/{name}-{timestamp}.mp4"]),
        ]
    }()
}

/// Per-Device mirroring overrides, shown as checkmark items and applied after the Profile.
public struct MirrorOverrides: Codable, Sendable, Equatable {
    /// Caps the longer side of the mirrored screen; nil keeps the Profile's value.
    public var maxSize: Int?
    public var audio: Bool
    public var alwaysOnTop: Bool
    public var screenOff: Bool
    public var stayAwake: Bool

    public init(maxSize: Int? = nil, audio: Bool = false, alwaysOnTop: Bool = true, screenOff: Bool = false, stayAwake: Bool = false) {
        self.maxSize = maxSize
        self.audio = audio
        self.alwaysOnTop = alwaysOnTop
        self.screenOff = screenOff
        self.stayAwake = stayAwake
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MirrorOverrides()
        maxSize = try c.decodeIfPresent(Int.self, forKey: .maxSize)
        audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? d.audio
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? d.alwaysOnTop
        screenOff = try c.decodeIfPresent(Bool.self, forKey: .screenOff) ?? d.screenOff
        stayAwake = try c.decodeIfPresent(Bool.self, forKey: .stayAwake) ?? d.stayAwake
    }

    /// Resolution caps offered in the menu.
    public static let maxSizeChoices = [720, 1080, 1440]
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
    /// The default Profile's name; nil means Balanced for a Phone and TV for a TV.
    public var profile: String?
    public var overrides: MirrorOverrides
    /// Extra Port Reverses for this Device (stage 2).
    public var portReverses: [Int]
    /// Remembered from the last connection, so a disconnected Device keeps its name and Kind.
    public var model: String?
    public var detectedKind: Kind?
    public var lastUsed: Date?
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
        self.extra = [:]
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case serial, nickname, lastIP, kind, autoConnect, pinnedPort, profile, overrides, portReverses
        case model, detectedKind, lastUsed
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
    public var extra: [String: JSONValue]

    public init(tools: ToolPaths = ToolPaths(), recordingsFolder: String = Config.defaultRecordingsFolder,
                profiles: [Profile] = Profile.defaults, devices: [DeviceConfig] = [],
                portReverses: [Int] = [], customCommands: [CustomCommand] = []) {
        self.tools = tools
        self.recordingsFolder = recordingsFolder
        self.profiles = profiles
        self.devices = devices
        self.portReverses = portReverses
        self.customCommands = customCommands
        self.extra = [:]
    }

    public static let defaultRecordingsFolder = "~/Movies/Droidbar"

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tools, recordingsFolder, profiles, devices, portReverses, customCommands
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tools = try c.decodeIfPresent(ToolPaths.self, forKey: .tools) ?? ToolPaths()
        recordingsFolder = try c.decodeIfPresent(String.self, forKey: .recordingsFolder) ?? Config.defaultRecordingsFolder
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? Profile.defaults
        devices = try c.decodeIfPresent([DeviceConfig].self, forKey: .devices) ?? []
        portReverses = try c.decodeIfPresent([Int].self, forKey: .portReverses) ?? []
        customCommands = try c.decodeIfPresent([CustomCommand].self, forKey: .customCommands) ?? []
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
    }

    // MARK: Queries

    public func device(_ id: DeviceID) -> DeviceConfig? {
        devices.first { $0.id == id }
    }

    public func profile(named name: String) -> Profile? {
        profiles.first { $0.name == name }
    }

    /// The default Profile for a Device: its own choice if it still exists, else Balanced for a
    /// Phone and TV for a TV, else the first Profile.
    public func defaultProfile(for device: DeviceConfig) -> Profile? {
        if let name = device.profile, let p = profile(named: name) { return p }
        let byKind = device.effectiveKind == .tv ? Profile.tvName : Profile.balancedName
        return profile(named: byKind) ?? profiles.first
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
