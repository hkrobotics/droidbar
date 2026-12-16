import Foundation

// MARK: Android emulators

/// What an Android emulator row shows.
public enum EmulatorStatus: String, Codable, Sendable {
    case stopped
    case starting
    case running
    case stopping

    public var label: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running: "Running"
        case .stopping: "Stopping…"
        }
    }
}

/// One Android emulator (AVD) as the menu shows it.
public struct EmulatorRow: Codable, Sendable, Equatable, Identifiable {
    /// The AVD name, which is also its identity.
    public var name: String
    public var status: EmulatorStatus
    /// `emulator-NNNN` while it runs.
    public var adbSerial: String?
    public var portReverses: [PortReverseRow]
    /// A scrcpy session droidbar started (or found) is running for it.
    public var isMirroring: Bool
    /// That session is recording to a file.
    public var isRecording: Bool
    /// Stop was chosen and scrcpy has not exited yet.
    public var isStopping = false

    public var id: String { name }

    public init(name: String, status: EmulatorStatus, adbSerial: String? = nil, portReverses: [PortReverseRow] = [],
                isMirroring: Bool = false, isRecording: Bool = false) {
        self.name = name
        self.status = status
        self.adbSerial = adbSerial
        self.portReverses = portReverses
        self.isMirroring = isMirroring
        self.isRecording = isRecording
    }
}

public enum EmulatorParser {
    /// Parses `emulator -list-avds`: one AVD name per line. Log lines the emulator sometimes
    /// prints first ("INFO    | …") contain spaces or `|` and are skipped.
    public static func parseAVDs(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
            else { return nil }
            return name
        }
    }

    /// Parses `adb -s emulator-NNNN emu avd name`: the AVD name, then `OK`.
    public static func parseAVDName(_ output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text == "OK" { continue }
            if text.hasPrefix("KO") || text.lowercased().hasPrefix("error") { return nil }
            return text
        }
        return nil
    }

    /// The console port in `emulator-5554`.
    public static func consolePort(ofSerial serial: String) -> Int? {
        guard serial.hasPrefix("emulator-") else { return nil }
        return Int(serial.dropFirst("emulator-".count))
    }

    /// The first free even console port from 5554, so a started emulator's adb serial is known
    /// in advance (`-port N` gives `emulator-N`).
    public static func freeConsolePort(used: Set<Int>) -> Int {
        stride(from: 5554, through: 5682, by: 2).first { !used.contains($0) } ?? 5554
    }

    /// Arguments for starting an AVD detached.
    public static func startArguments(avd: String, port: Int, mode: EmulatorStartMode) -> [String] {
        var args = ["-avd", avd, "-port", String(port)]
        switch mode {
        case .normal: break
        case .coldBoot: args.append("-no-snapshot-load")
        case .wipeData: args.append("-wipe-data")
        }
        return args
    }
}

public enum EmulatorStartMode: String, Sendable, Codable {
    case normal
    case coldBoot
    case wipeData
}

// MARK: iOS simulators

/// One iOS simulator from `xcrun simctl list -j devices available`.
public struct SimulatorRow: Codable, Sendable, Equatable, Identifiable {
    public var udid: String
    public var name: String
    /// e.g. `iOS 27.2`.
    public var runtime: String
    public var runtimeIdentifier: String
    /// simctl's state: `Shutdown`, `Booted`, `Booting`, `Shutting Down`, …
    public var state: String
    /// `lastBootedAt`, or `lastUsedAt` when simctl reports that instead.
    public var lastBootedAt: Date?

    public var id: String { udid }
    public var isBooted: Bool { state == "Booted" }
    public var isShutdown: Bool { state == "Shutdown" }

    public init(udid: String, name: String, runtime: String, runtimeIdentifier: String, state: String, lastBootedAt: Date? = nil) {
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.runtimeIdentifier = runtimeIdentifier
        self.state = state
        self.lastBootedAt = lastBootedAt
    }
}

public enum SimctlParser {
    public static let listArguments = ["simctl", "list", "-j", "devices", "available"]

    private struct Listing: Decodable {
        var devices: [String: [Device]]
    }

    private struct Device: Decodable {
        var udid: String
        var name: String
        var state: String?
        var isAvailable: Bool?
        var lastBootedAt: String?
        var lastUsedAt: String?
    }

    /// Parses simctl's JSON. Returns nil when it is not simctl JSON at all.
    public static func parse(_ json: String) -> [SimulatorRow]? {
        guard let listing = try? JSONDecoder().decode(Listing.self, from: Data(json.utf8)) else { return nil }
        var rows: [SimulatorRow] = []
        for (runtimeID, devices) in listing.devices {
            let runtime = runtimeName(runtimeID)
            for device in devices where device.isAvailable != false {
                let date = (device.lastBootedAt ?? device.lastUsedAt).flatMap { try? Date($0, strategy: .iso8601) }
                rows.append(SimulatorRow(udid: device.udid, name: device.name, runtime: runtime,
                                         runtimeIdentifier: runtimeID, state: device.state ?? "Shutdown", lastBootedAt: date))
            }
        }
        return rows.sorted { a, b in
            if a.runtime != b.runtime { return runtimeOrder(a.runtime, b.runtime) }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-2` → `iOS 27.2`.
    public static func runtimeName(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = last.split(separator: "-").map(String.init)
        guard parts.count >= 2 else { return last }
        return parts[0] + " " + parts.dropFirst().joined(separator: ".")
    }

    /// Platform by name, newer versions first.
    static func runtimeOrder(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: " ", maxSplits: 1), pb = b.split(separator: " ", maxSplits: 1)
        if pa.first != pb.first { return (pa.first ?? "") < (pb.first ?? "") }
        return a.localizedStandardCompare(b) == .orderedDescending
    }
}

public enum SimulatorList {
    /// How many simulators the top level shows besides booted ones.
    public static let recentLimit = 5

    /// Booted simulators and the most recently booted ones go at the top level (booted ones
    /// always, the rest up to `limit` in all); everything else goes under "More simulators",
    /// grouped by runtime.
    public static func split(_ simulators: [SimulatorRow], limit: Int = recentLimit)
        -> (recent: [SimulatorRow], more: [(runtime: String, simulators: [SimulatorRow])])
    {
        let active = simulators.filter { !$0.isShutdown }
        let used = simulators.filter { $0.isShutdown && $0.lastBootedAt != nil }
            .sorted { $0.lastBootedAt! > $1.lastBootedAt! }
        let recent = active + used.prefix(max(0, limit - active.count))
        let recentIDs = Set(recent.map(\.udid))
        var more: [(runtime: String, simulators: [SimulatorRow])] = []
        for sim in simulators where !recentIDs.contains(sim.udid) {
            if let index = more.firstIndex(where: { $0.runtime == sim.runtime }) {
                more[index].simulators.append(sim)
            } else {
                more.append((sim.runtime, [sim]))
            }
        }
        return (recent, more)
    }
}
