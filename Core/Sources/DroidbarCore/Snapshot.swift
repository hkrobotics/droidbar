import Foundation

/// What a Device row shows.
public enum DeviceStatus: String, Codable, Sendable {
    case mirroring
    case connected
    case connecting
    /// Connected but the Device has not allowed this Mac (USB or Pinned Port prompt).
    case unauthorized
    /// A Wireless debugging port answered but refused this Mac: it needs Pair.
    case notPaired
    case offline
    case notConnected
    /// A Pending Device that has never Connected.
    case pending

    public var label: String {
        switch self {
        case .mirroring: "Mirroring"
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .unauthorized: "Allow on device"
        case .notPaired: "Not paired"
        case .offline: "Offline"
        case .notConnected: "Not connected"
        case .pending: "Pending"
        }
    }

    public var isConnected: Bool { self == .connected || self == .mirroring }
}

/// One Device as the menu shows it.
public struct DeviceRow: Codable, Sendable, Equatable, Identifiable {
    public var id: DeviceID
    public var name: String
    public var serial: String?
    public var kind: Kind
    public var kindOverridden: Bool
    public var status: DeviceStatus
    /// The route of the connection in use (or the best one seen).
    public var route: Route?
    /// adb's transport name for that connection.
    public var adbSerial: String?
    public var address: String?
    /// False for a Device adb sees that droidbar does not remember (not yet identified).
    public var isRemembered: Bool
    public var isPending: Bool
    public var autoConnect: Bool
    public var pinnedPort: Bool
    public var defaultProfile: String?
    public var overrides: MirrorOverrides
    public var lastUsed: Date?
    public var mirroringPID: Int32?
    /// The Mirroring session is recording to a file.
    public var isRecording = false
    /// Stop was chosen and scrcpy has not exited yet.
    public var isStopping = false
    /// The shared and own Port Reverses, and any other active ones.
    public var portReverses: [PortReverseRow] = []
    /// Audio, Always on Top, screen off and stay awake as Mirroring would use them: the default
    /// Profile's options with the overrides applied.
    public var effective = EffectiveSwitches(options: [])
    /// Notification Mirroring is switched on.
    public var battery: Battery?
    public var mutedPackages: [String] = []
    public var cameraZoom: CameraZoom = .normal
    public var everyday30 = false
    public var notifications = false
    /// A `notification_enqueue` stream is running for it.
    public var notificationsStreaming = false
    public var pinnedApps: [AppRef] = []
    /// Recently opened apps that are not pinned, at most 5.
    public var recentApps: [AppRef] = []
    /// "Use Mac Keyboard & Mouse" (`scrcpy --otg`), when running.
    public var keyboardAndMouse: KeyboardAndMouseState?

    public var statusText: String {
        if status == .connected, let route { return "Connected (\(route.label))" }
        return status.label
    }
}

public enum KeyboardAndMouseState: String, Codable, Sendable {
    case running
    /// Stop was chosen and scrcpy has not exited yet.
    case stopping
}

/// A Profile as the menu shows it.
public struct ProfileSummary: Codable, Sendable, Equatable {
    public var name: String
    public var description: String?
    public var icon: String?

    public init(name: String, description: String? = nil, icon: String? = nil) {
        self.name = name
        self.description = description
        self.icon = icon
    }

    public init(_ profile: Profile) {
        self.init(name: profile.name, description: profile.description, icon: profile.icon)
    }
}

/// An open App Window.
public struct AppWindowRow: Codable, Sendable, Equatable {
    public var pid: Int32
    public var deviceID: DeviceID
    /// Nil for a Desktop.
    public var package: String?
    public var title: String
    /// Close was chosen and scrcpy has not exited yet.
    public var isClosing: Bool

    public init(pid: Int32, deviceID: DeviceID, package: String?, title: String, isClosing: Bool = false) {
        self.pid = pid
        self.deviceID = deviceID
        self.package = package
        self.title = title
        self.isClosing = isClosing
    }
}

public struct ToolStatus: Codable, Sendable, Equatable {
    public var tool: Tool
    public var path: String?
    public var installHint: String
}

/// Everything the menu shows, built in one go. Equal snapshots mean nothing to redraw.
public struct Snapshot: Codable, Sendable, Equatable {
    public var configPath: String
    /// Why the config file is not being used, if it is not.
    public var configProblem: String?
    public var tools: [ToolStatus]
    public var devices: [DeviceRow]
    public var profiles: [ProfileSummary]
    /// A long action in progress, like a network Scan.
    public var activity: String?
    /// The last thing that went wrong, shown until the next action.
    public var message: String?
    /// Android emulators (AVDs), sorted by name.
    public var emulators: [EmulatorRow] = []
    /// iOS simulators, grouped by runtime.
    public var simulators: [SimulatorRow] = []
    /// Nil until simctl has answered once; false when Xcode's simctl is not available.
    public var simulatorsAvailable: Bool? = nil
    /// The shared Port Reverse list.
    public var sharedPortReverses: [Int] = []
    public var customCommands: [CustomCommand] = []
    /// Open App Windows, oldest first.
    public var appWindows: [AppWindowRow] = []
    /// Set by the app, not the manager: macOS does not allow Droidbar's notifications, so
    /// Notification Mirroring cannot show anything.
    public var macNotificationsDenied = false

    public var anyConnected: Bool { devices.contains { $0.status.isConnected } }
    /// Mirroring, or an App Window open: what the menu-bar icon shows as Mirroring.
    public var anyMirroring: Bool {
        devices.contains { $0.status == .mirroring } || emulators.contains(where: \.isMirroring) || !appWindows.isEmpty
    }

    public func appWindows(for id: DeviceID) -> [AppWindowRow] { appWindows.filter { $0.deviceID == id } }
    public var profileNames: [String] { profiles.map(\.name) }

    public func tool(_ tool: Tool) -> ToolStatus? { tools.first { $0.tool == tool } }
    public func has(_ tool: Tool) -> Bool { self.tool(tool)?.path != nil }

    public static let empty = Snapshot(configPath: "", configProblem: nil, tools: [], devices: [], profiles: [], activity: nil, message: nil)

    /// Connected and Mirroring first, then most recently used, then by name.
    public static func sorted(_ rows: [DeviceRow]) -> [DeviceRow] {
        rows.sorted { a, b in
            if a.status.isConnected != b.status.isConnected { return a.status.isConnected }
            switch (a.lastUsed, b.lastUsed) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

extension Snapshot {
    /// JSON for `--dump-state`, with derived flags included.
    public func dumpJSON() throws -> String {
        struct Dump: Encodable {
            var snapshot: Snapshot
            var anyConnected: Bool
            var anyMirroring: Bool
            enum CodingKeys: String, CodingKey { case anyConnected, anyMirroring }
            func encode(to encoder: any Encoder) throws {
                try snapshot.encode(to: encoder)
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(anyConnected, forKey: .anyConnected)
                try c.encode(anyMirroring, forKey: .anyMirroring)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Dump(snapshot: self, anyConnected: anyConnected, anyMirroring: anyMirroring))
        return String(decoding: data, as: UTF8.self)
    }
}

extension Snapshot {
    public var quickOpenDevice: DeviceRow? { devices.first { $0.status.isConnected } }
}

public struct Battery: Codable, Sendable, Equatable {
    public var level: Int
    public var charging: Bool
    public var low: Bool { !charging && level <= 20 }
    public var label: String { "\(level)%" + (charging ? " ⚡" : "") }

    public init?(_ dump: String) {
        var values: [String: Int] = [:]
        for line in dump.split(separator: "\n") {
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2 { values[pair[0].trimmingCharacters(in: .whitespaces)] = Int(pair[1].trimmingCharacters(in: .whitespaces)) }
        }
        let scale = values["scale"] ?? 100
        guard let raw = values["level"], scale > 0, scale <= 100000, (0...scale).contains(raw) else { return nil }
        level = raw * 100 / scale
        charging = values["status"] == 2 || values["status"] == 5
    }
}
