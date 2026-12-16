import Foundation

/// One active `adb reverse` rule: a port on the Device that reaches a port on the Mac.
public struct ReverseRule: Codable, Sendable, Equatable, Hashable {
    public var devicePort: Int
    public var hostPort: Int

    public init(devicePort: Int, hostPort: Int) {
        self.devicePort = devicePort
        self.hostPort = hostPort
    }
}

/// Where a Port Reverse in a submenu comes from.
public enum PortReverseSource: String, Codable, Sendable {
    /// The shared list in the config file.
    case shared
    /// The Device's own extras.
    case device
    /// Active on the Device but set by something else (another tool, an earlier session).
    case other
}

/// One row of a "Port Reverses" submenu.
public struct PortReverseRow: Codable, Sendable, Equatable {
    public var devicePort: Int
    public var hostPort: Int
    public var source: PortReverseSource
    public var active: Bool

    public init(devicePort: Int, hostPort: Int, source: PortReverseSource, active: Bool) {
        self.devicePort = devicePort
        self.hostPort = hostPort
        self.source = source
        self.active = active
    }

    public var title: String {
        devicePort == hostPort ? "tcp:\(devicePort)" : "tcp:\(devicePort) → Mac tcp:\(hostPort)"
    }
}

public enum PortReverses {
    /// Parses `adb reverse --list`: `<transport> tcp:<device> tcp:<mac>` per line. Rules that
    /// are not TCP to TCP (local sockets) are skipped.
    public static func parseList(_ output: String) -> [ReverseRule] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 2 else { return nil }
            func tcp(_ token: Substring) -> Int? {
                guard token.hasPrefix("tcp:") else { return nil }
                return Int(token.dropFirst(4))
            }
            guard let device = tcp(tokens[tokens.count - 2]), let host = tcp(tokens[tokens.count - 1]) else { return nil }
            return ReverseRule(devicePort: device, hostPort: host)
        }
    }

    /// The ports a connection should have: the shared list, then the Device's extras, once each.
    public static func wanted(shared: [Int], own: [Int]) -> [Int] {
        var seen = Set<Int>()
        return (shared + own).filter { valid($0) && seen.insert($0).inserted }
    }

    /// The wanted ports that are not already reversed to the same port on the Mac.
    /// An empty result means `adb reverse` does not need to run.
    public static func missing(wanted: [Int], active: [ReverseRule]) -> [Int] {
        let have = Set(active)
        return wanted.filter { !have.contains(ReverseRule(devicePort: $0, hostPort: $0)) }
    }

    /// The submenu rows: every wanted port (checked when active), then active rules nobody here asked for.
    public static func rows(shared: [Int], own: [Int], active: [ReverseRule]) -> [PortReverseRow] {
        let have = Set(active)
        var rows: [PortReverseRow] = []
        var listed = Set<ReverseRule>()
        for port in wanted(shared: shared, own: own) {
            let rule = ReverseRule(devicePort: port, hostPort: port)
            listed.insert(rule)
            rows.append(PortReverseRow(devicePort: port, hostPort: port,
                                       source: shared.contains(port) ? .shared : .device, active: have.contains(rule)))
        }
        for rule in active where !listed.contains(rule) {
            listed.insert(rule)
            rows.append(PortReverseRow(devicePort: rule.devicePort, hostPort: rule.hostPort, source: .other, active: true))
        }
        return rows
    }

    public static func valid(_ port: Int) -> Bool { (1...65535).contains(port) }

    /// Reads a port typed into a prompt ("8081" or "tcp:8081").
    public static func parsePort(_ text: String) -> Int? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("tcp:") { t.removeFirst(4) }
        guard let port = Int(t), valid(port) else { return nil }
        return port
    }
}
