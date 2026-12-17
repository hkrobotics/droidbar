import Foundation

/// The state adb reports for one transport in `adb devices`.
public enum AdbState: String, Codable, Sendable {
    case device
    case offline
    case unauthorized
    case authorizing
    case connecting
    case noPermissions = "no permissions"
    case recovery
    case sideload
    case bootloader
    case rescue
    case host
    case unknown

    public var isOnline: Bool { self == .device }
}

/// How a connection reaches a Device. Declared in order of preference: only the best one is kept.
public enum Route: String, Codable, Sendable, Comparable {
    case usb
    case pinnedPort
    case wirelessDebugging

    var rank: Int {
        switch self {
        case .usb: 0
        case .pinnedPort: 1
        case .wirelessDebugging: 2
        }
    }

    public static func < (lhs: Route, rhs: Route) -> Bool { lhs.rank < rhs.rank }

    public var label: String {
        switch self {
        case .usb: "USB"
        case .pinnedPort: "Pinned Port"
        case .wirelessDebugging: "Wireless debugging"
        }
    }
}

/// The classic adb port, kept open by a Pinned Port.
public let pinnedPortNumber = 5555

/// One line of `adb devices -l`: a single connection, not necessarily a whole Device.
public struct AdbConnection: Sendable, Equatable, Codable {
    /// adb's transport name: a USB serial, `ip:port`, or an mDNS service name.
    public var id: String
    public var state: AdbState
    public var route: Route
    public var ip: String?
    public var port: Int?
    public var model: String?
    public var product: String?
    public var deviceName: String?
    public var transportID: String?
    public var isEmulator: Bool
    /// The Device serial when it can be read from the transport name alone (USB, mDNS).
    public var serialHint: String?

    public init(id: String, state: AdbState, route: Route, ip: String? = nil, port: Int? = nil,
                model: String? = nil, product: String? = nil, deviceName: String? = nil,
                transportID: String? = nil, isEmulator: Bool = false, serialHint: String? = nil) {
        self.id = id
        self.state = state
        self.route = route
        self.ip = ip
        self.port = port
        self.model = model
        self.product = product
        self.deviceName = deviceName
        self.transportID = transportID
        self.isEmulator = isEmulator
        self.serialHint = serialHint
    }

    /// True for connections that `adb disconnect` can drop (anything not over USB).
    public var isNetwork: Bool { route != .usb }
}

/// What `adb connect` reported.
public enum ConnectOutcome: Sendable, Equatable {
    case connected
    /// The port answered but the Device does not trust this Mac.
    case unauthorized
    case refused
    case unreachable
    case failed(String)
}

/// Properties read from a connected Device with `AdbParser.identifyScript`.
public struct DeviceProperties: Sendable, Equatable, Codable {
    public var serial: String?
    public var model: String?
    public var manufacturer: String?
    public var characteristics: String?
    public var hasLeanback: Bool
    /// `service.adb.tcp.port`: 5555 when classic adb is listening on the network.
    public var tcpPort: Int?
    public var wifiIP: String?

    public init(serial: String? = nil, model: String? = nil, manufacturer: String? = nil,
                characteristics: String? = nil, hasLeanback: Bool = false, tcpPort: Int? = nil, wifiIP: String? = nil) {
        self.serial = serial
        self.model = model
        self.manufacturer = manufacturer
        self.characteristics = characteristics
        self.hasLeanback = hasLeanback
        self.tcpPort = tcpPort
        self.wifiIP = wifiIP
    }

    /// TV when the Device reports itself as a television, otherwise Phone.
    public var kind: Kind {
        let traits = (characteristics ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return traits.contains("tv") || hasLeanback ? .tv : .phone
    }

    public var isListeningOnPinnedPort: Bool { tcpPort == pinnedPortNumber }
}

public enum AdbParser {
    /// Parses `adb devices -l`. Header lines and adb server start-up messages are skipped.
    public static func parseDevices(_ output: String) -> [AdbConnection] {
        output.split(whereSeparator: \.isNewline).compactMap { parseDeviceLine(String($0)) }
    }

    static func parseDeviceLine(_ line: String) -> AdbConnection? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("*"), !trimmed.hasPrefix("List of devices"),
              !trimmed.hasPrefix("adb server"), !trimmed.hasPrefix("error:")
        else { return nil }
        guard let gap = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let id = String(trimmed[..<gap])
        var rest = trimmed[gap...].trimmingCharacters(in: .whitespaces)

        let state: AdbState
        if rest.hasPrefix(AdbState.noPermissions.rawValue) {
            state = .noPermissions
            // The explanation runs up to the first key:value token; skip it word by word below.
        } else {
            let word = rest.prefix { !$0.isWhitespace }
            state = AdbState(rawValue: String(word)) ?? .unknown
            rest = String(rest.dropFirst(word.count))
        }

        var fields: [String: String] = [:]
        for token in rest.split(whereSeparator: \.isWhitespace) {
            guard let colon = token.firstIndex(of: ":") else { continue }
            let key = token[..<colon]
            guard !key.isEmpty, key.allSatisfy({ $0.isLowercase || $0 == "_" }) else { continue }
            fields[String(key)] = String(token[token.index(after: colon)...])
        }

        var connection = AdbConnection(
            id: id, state: state, route: .usb,
            model: fields["model"], product: fields["product"], deviceName: fields["device"],
            transportID: fields["transport_id"]
        )
        if id.hasPrefix("emulator-") {
            connection.isEmulator = true
        } else if let (ip, port) = splitAddress(id) {
            connection.ip = ip
            connection.port = port
            connection.route = port == pinnedPortNumber ? .pinnedPort : .wirelessDebugging
        } else if let mdns = parseMDNSName(id) {
            connection.route = mdns.isTLS ? .wirelessDebugging : .pinnedPort
            connection.serialHint = mdns.serial
        } else {
            connection.serialHint = id
        }
        return connection
    }

    /// Splits `1.2.3.4:5555` or `[fe80::1]:5555` into host and port.
    public static func splitAddress(_ value: String) -> (String, Int)? {
        if value.hasPrefix("["), let close = value.firstIndex(of: "]") {
            let host = String(value[value.index(after: value.startIndex)..<close])
            let after = value[value.index(after: close)...]
            guard after.hasPrefix(":"), let port = Int(after.dropFirst()) else { return nil }
            return (host, port)
        }
        guard let colon = value.lastIndex(of: ":") else { return nil }
        let host = String(value[..<colon])
        guard let port = Int(value[value.index(after: colon)...]), isIPv4(host) else { return nil }
        return (host, port)
    }

    public static func isIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy(\.isASCII) && (UInt8(part) != nil)
        }
    }

    /// `adb-<serial>-<suffix>._adb-tls-connect._tcp` (Wireless debugging) or
    /// `adb-<serial>-<suffix>._adb._tcp` (classic adb advertised over mDNS).
    static func parseMDNSName(_ id: String) -> (serial: String?, isTLS: Bool)? {
        let isTLS = id.contains("._adb-tls-connect._tcp")
        guard isTLS || id.contains("._adb._tcp") else { return nil }
        guard let dot = id.firstIndex(of: ".") else { return (nil, isTLS) }
        var instance = id[..<dot]
        guard instance.hasPrefix("adb-") else { return (nil, isTLS) }
        instance = instance.dropFirst(4)
        if let dash = instance.lastIndex(of: "-") { instance = instance[..<dash] }
        return (instance.isEmpty ? nil : String(instance), isTLS)
    }

    /// Classifies the text `adb connect` prints. adb exits 0 even on failure, so only the text counts.
    public static func parseConnect(_ output: String) -> ConnectOutcome {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.hasPrefix("connected to") || lower.hasPrefix("already connected to") { return .connected }
        if lower.contains("authenticate") || lower.contains("unauthorized") { return .unauthorized }
        if lower.contains("connection refused") { return .refused }
        if lower.contains("no route to host") || lower.contains("timed out") || lower.contains("host is down")
            || lower.contains("network is unreachable") {
            return .unreachable
        }
        return .failed(text.isEmpty ? "adb connect printed nothing" : text)
    }

    static let sectionMarker = "__droidbar__"

    /// A shell script run with `adb shell` to identify a Device in one round trip.
    /// Prints all properties, then the leanback feature check, then the Wi-Fi address.
    public static let identifyScript = """
    getprop; echo \(sectionMarker); \
    case "$(getprop ro.build.characteristics)" in *tv*) echo true;; *) pm has-feature android.software.leanback 2>/dev/null;; esac; \
    echo \(sectionMarker); ip -4 -o addr show wlan0 2>/dev/null
    """

    /// Parses `getprop` output: `[key]: [value]` per line.
    public static func parseProperties(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("["), let keyEnd = line.range(of: "]: [") else { continue }
            let key = line[line.index(after: line.startIndex)..<keyEnd.lowerBound]
            var value = line[keyEnd.upperBound...]
            if value.hasSuffix("]") { value = value.dropLast() }
            result[String(key)] = String(value)
        }
        return result
    }

    /// Parses the output of `identifyScript`.
    public static func parseIdentify(_ output: String) -> DeviceProperties {
        let sections = output.components(separatedBy: sectionMarker)
        let props = parseProperties(sections.first ?? "")
        let leanback = sections.count > 1 && sections[1].trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        let wifi = sections.count > 2 ? parseInetAddress(sections[2]) : nil
        func value(_ key: String) -> String? {
            guard let v = props[key]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
            return v
        }
        return DeviceProperties(
            serial: value("ro.serialno") ?? value("ro.boot.serialno"),
            model: value("ro.product.model"),
            manufacturer: value("ro.product.manufacturer"),
            characteristics: value("ro.build.characteristics"),
            hasLeanback: leanback,
            tcpPort: value("service.adb.tcp.port").flatMap(Int.init),
            wifiIP: wifi
        )
    }

    /// Finds `inet a.b.c.d/nn` in `ip addr` output.
    static func parseInetAddress(_ output: String) -> String? {
        let tokens = output.split(whereSeparator: \.isWhitespace)
        for (i, token) in tokens.enumerated() where token == "inet" && i + 1 < tokens.count {
            let address = tokens[i + 1].split(separator: "/").first.map(String.init) ?? ""
            if isIPv4(address) { return address }
        }
        return nil
    }
}

extension AdbParser {
    static func wirelessPorts(_ services: String, host: String) -> [Int] {
        services.split(separator: "\n").compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, fields[1].trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "_adb-tls-connect._tcp",
                  fields[2].hasPrefix(host + ":"), let port = Int(fields[2].dropFirst(host.count + 1)),
                  (1...65535).contains(port) else { return nil }
            return port
        }
    }
}

public enum PhoneControl: String, CaseIterable, Sendable {
    case play, louder, quieter, lock, priority, off
    public var details: (String, String, String) {
        switch self {
        case .play: ("Play or Pause", "playpause", "input keyevent 85")
        case .louder: ("Volume Up", "speaker.wave.3", "input keyevent 24")
        case .quieter: ("Volume Down", "speaker.wave.1", "input keyevent 25")
        case .lock: ("Lock Screen", "lock", "input keyevent 223")
        case .priority: ("Do Not Disturb On", "moon.fill", "cmd notification set_dnd priority")
        case .off: ("Do Not Disturb Off", "moon", "cmd notification set_dnd off")
        }
    }
}

extension DeviceManager {
    func deviceCommand(_ id: DeviceID, _ args: [String], timeout: Duration = .seconds(10)) async -> ProcessResult {
        guard let adb = tools.url(.adb), let serial = adbSerial(for: .device(id)) else {
            return ProcessResult(exitCode: -1, stdout: "", stderr: "Device unavailable")
        }
        return await env.runner.run(adb, ["-s", serial] + args, timeout: timeout)
    }

    public func control(_ id: DeviceID, _ control: PhoneControl) async -> Bool {
        await deviceCommand(id, ["shell", control.details.2]).succeeded
    }
}

extension DeviceManager {
    static func sendArguments(_ kind: String, value: String) -> [String]? {
        guard !value.isEmpty else { return nil }
        switch kind {
        case "link":
            guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
            return ["shell", "am start -a android.intent.action.VIEW -d " + CustomCommandRunner.shellQuote(value)]
        case "text":
            guard value.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
            // Android input interprets %s as a space. Send literal percent signs separately.
            let commands = value.components(separatedBy: "%").map { "input text " + CustomCommandRunner.shellQuote($0) }
            return ["shell", commands.joined(separator: " && input text '%' && ")]
        case "file": return ["push", URL(fileURLWithPath: value).path, "/sdcard/Download/"]
        default: return nil
        }
    }

    public func send(_ id: DeviceID, kind: String, value: String) async -> Bool {
        if kind == "text" {
            guard !value.isEmpty, let adb = tools.url(.adb), let serial = adbSerial(for: .device(id)) else { return false }
            let shell = ["-s", serial, "shell", "-T"]
            if let script = Self.sendArguments(kind, value: value)?.last {
                return await env.runner.sendPrivateInput(Data((script + "\n").utf8), to: adb, arguments: shell + ["sh"])
            }
            guard let helper = env.iconHelper,
                  await env.runner.run(adb, AppIconFetcher.pushArguments(adbSerial: serial, helper: helper)).succeeded else { return false }
            let command = "CLASSPATH=\(AppIconFetcher.remotePath) app_process / droidbar.AppIcons clipboard && input keyevent 279"
            return await env.runner.sendPrivateInput(Data(value.utf8), to: adb, arguments: shell + [command])
        }
        guard let args = Self.sendArguments(kind, value: value) else { return false }
        return await deviceCommand(id, args, timeout: .seconds(120)).succeeded
    }
}

extension DeviceManager {
    static func imageScript(_ kind: String) -> String? {
        let folders: String
        switch kind {
        case "photo": folders = "/sdcard/DCIM/Camera"
        case "screenshot": folders = "/sdcard/Pictures/Screenshots /sdcard/DCIM/Screenshots"
        default: return nil
        }
        return """
        file=$(find \(folders) -maxdepth 1 -type f 2>/dev/null | grep -Ei '\\.(jpe?g|png|webp|heic)$' | while IFS= read -r f; do stat -c '%Y %n' "$f"; done | sort -rn | head -1 | cut -d' ' -f2-)
        [ -n "$file" ] && cat "$file"
        """
    }

    public func grab(_ id: DeviceID, kind: String) async -> Data? {
        guard let script = Self.imageScript(kind), let adb = tools.url(.adb), let serial = adbSerial(for: .device(id)) else { return nil }
        let result = await env.runner.runForData(adb, ["-s", serial, "exec-out", script], timeout: .seconds(60))
        return result.succeeded && !result.stdout.isEmpty ? result.stdout : nil
    }
}

extension DeviceManager {
    static func developerScript(_ kind: String, value: String) -> String? {
        switch kind {
        case "link":
            guard URL(string: value)?.scheme != nil else { return nil }
            return "am start -a android.intent.action.VIEW -d " + CustomCommandRunner.shellQuote(value)
        case "dark": return "if cmd uimode night | grep -qi yes; then cmd uimode night no; else cmd uimode night yes; fi"
        case "clean":
            let demo = "am broadcast -a com.android.systemui.demo -e command "
            return "[ $(settings get global sysui_demo_allowed) = 1 ] && " + demo + "enter && " + demo + "clock -e hhmm 0941 && " + demo + "battery -e level 100 -e plugged false && " + demo + "notifications -e visible false"
        case "restore": return "am broadcast -a com.android.systemui.demo -e command exit"
        case "clear", "uninstall", "log":
            guard value.wholeMatch(of: /[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+/) != nil else { return nil }
            return kind == "log" ? "pidof -s " + value : "pm " + kind + " --user current " + value
        default: return nil
        }
    }

    public func developer(_ id: DeviceID, kind: String, value: String) async -> Bool {
        guard let script = Self.developerScript(kind, value: value) else { return false }
        let result = await deviceCommand(id, ["shell", script], timeout: .seconds(30))
        return result.succeeded && !result.output.contains("Error:") && !result.output.contains("Failure")
    }

    public func appLog(_ id: DeviceID, package: String) async -> LineStream? {
        guard let script = Self.developerScript("log", value: package), let adb = tools.url(.adb),
              let serial = adbSerial(for: .device(id)) else { return nil }
        let result = await deviceCommand(id, ["shell", script])
        guard let pid = Int(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
        return try? env.lineStream(adb, ["-s", serial, "logcat", "-b", "main", "--pid=\(pid)", "-T", "1"])
    }
}
