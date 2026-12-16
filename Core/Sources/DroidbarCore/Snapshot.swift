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

    public var statusText: String {
        if status == .connected, let route { return "Connected (\(route.label))" }
        return status.label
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
    public var profiles: [String]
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

    public var anyConnected: Bool { devices.contains { $0.status.isConnected } }
    public var anyMirroring: Bool { devices.contains { $0.status == .mirroring } || emulators.contains(where: \.isMirroring) }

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
