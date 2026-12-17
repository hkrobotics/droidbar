import Foundation

/// One `notification_enqueue` event from the Device's `events` log buffer: a notification was
/// posted or updated. It carries no text; that is read from `dumpsys notification` afterwards.
public struct NotificationEnqueue: Sendable, Equatable {
    public var uid: Int
    public var package: String
    public var id: Int
    /// "null" when the app gave no tag, as Android prints it.
    public var tag: String
    public var user: Int
    public var flags: Int

    public init(uid: Int, package: String, id: Int, tag: String, user: Int, flags: Int) {
        self.uid = uid
        self.package = package
        self.id = id
        self.tag = tag
        self.user = user
        self.flags = flags
    }

    /// `Notification.FLAG_ONGOING_EVENT`: music, navigation, downloads, foreground services.
    public static let ongoingFlag = 0x2
    /// `Notification.FLAG_GROUP_SUMMARY`: the header of a bundle; its children come on their own.
    public static let groupSummaryFlag = 0x200

    public var isOngoing: Bool { flags & Self.ongoingFlag != 0 }
    public var isGroupSummary: Bool { flags & Self.groupSummaryFlag != 0 }
    /// Worth showing on the Mac: not ongoing and not a group summary.
    public var isShowable: Bool { !isOngoing && !isGroupSummary }

    /// The record key `dumpsys notification` prints: `<user>|<package>|<id>|<tag>|<uid>`.
    public var key: String { "\(user)|\(package)|\(id)|\(tag)|\(uid)" }

    /// `adb logcat` arguments for the stream: the `events` buffer, raw format, only
    /// `notification_enqueue`, starting at `since` (seconds since 1970, as the Device's clock
    /// reads it) so nothing older is replayed.
    public static func logcatArguments(adbSerial: String, since: Date) -> [String] {
        ["-s", adbSerial, "logcat", "-b", "events", "-v", "raw", "-T", String(format: "%.3f", since.timeIntervalSince1970),
         "notification_enqueue:I", "*:S"]
    }

    /// Flag names as Android 16 prints them (`flags=LOCAL_ONLY|GROUP_SUMMARY`); older versions
    /// print hex (`flags=0xa`), and a zero may be printed as `0`.
    static let flagNames: [String: Int] = [
        "SHOW_LIGHTS": 0x1, "ONGOING_EVENT": 0x2, "INSISTENT": 0x4, "ONLY_ALERT_ONCE": 0x8, "AUTO_CANCEL": 0x10,
        "NO_CLEAR": 0x20, "FOREGROUND_SERVICE": 0x40, "HIGH_PRIORITY": 0x80, "LOCAL_ONLY": 0x100, "GROUP_SUMMARY": 0x200,
        "AUTOGROUP_SUMMARY": 0x400, "CAN_COLORIZE": 0x800, "BUBBLE": 0x1000, "NO_DISMISS": 0x2000,
        "FSI_REQUESTED_BUT_DENIED": 0x4000, "USER_INITIATED_JOB": 0x8000,
    ]

    static func parseFlags(_ text: String) -> Int? {
        if text.hasPrefix("0x") { return Int(text.dropFirst(2), radix: 16) }
        if let decimal = Int(text) { return decimal }
        let names = text.split(separator: "|")
        guard !names.isEmpty, names.allSatisfy({ $0.allSatisfy { $0.isUppercase || $0 == "_" || $0.isNumber } }) else { return nil }
        return names.reduce(0) { $0 | (flagNames[String($1)] ?? 0) }
    }

    /// Parses a line of `logcat -b events` output, raw or with the usual time prefix:
    /// `[10361,5365,com.example.app,73001,some-tag,0,Notification(channel=x ... flags=0xa ...),0]`.
    /// Fields: uid, pid, package, id, tag, user, then the notification. A tag may contain commas.
    public static func parse(_ line: String) -> NotificationEnqueue? {
        var text = Substring(line)
        if let marker = text.range(of: "notification_enqueue:") { text = text[marker.upperBound...] }
        text = text.drop { $0 == " " }
        guard text.hasPrefix("["), let notification = text.range(of: ",Notification(") else { return nil }
        let head = text[text.index(after: text.startIndex)..<notification.lowerBound]
        // uid, pid, package, id come first; the user is last; the tag is whatever is between.
        let fields = head.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 6, let uid = Int(fields[0]), Int(fields[1]) != nil, let id = Int(fields[3]),
              let user = Int(fields[fields.count - 1])
        else { return nil }
        let package = String(fields[2])
        guard !package.isEmpty else { return nil }
        let tag = fields[4..<(fields.count - 1)].joined(separator: ",")
        let body = text[notification.upperBound...]
        guard let flagsMatch = body.firstMatch(of: /\bflags=([A-Za-z0-9_|]+)/), let flags = parseFlags(String(flagsMatch.1))
        else { return nil }
        return NotificationEnqueue(uid: uid, package: package, id: id, tag: tag, user: user, flags: flags)
    }
}

/// A notification as `dumpsys notification --noredact` describes it.
public struct NotificationRecord: Sendable, Equatable {
    public var key: String
    public var package: String
    public var id: Int?
    public var importance: Int?
    public var title: String?
    public var text: String?

    public init(key: String, package: String, id: Int?, importance: Int?, title: String?, text: String?) {
        self.key = key
        self.package = package
        self.id = id
        self.importance = importance
        self.title = title
        self.text = text
    }

    /// Android's `IMPORTANCE_DEFAULT`; lower ones are silent and are not mirrored.
    public static let minimumImportance = 3

    public static let dumpsysArguments = ["shell", "dumpsys", "notification", "--noredact"]

    /// Reads the `NotificationRecord(...)` blocks: the header line gives the package, id,
    /// importance and key; `android.title=` and `android.text=` lines inside it give the text.
    /// Values look like `String (Some text)` or `SpannableString (Some text)`; the type is ignored.
    public static func parse(_ dump: String) -> [NotificationRecord] {
        var records: [NotificationRecord] = []
        var current: NotificationRecord?
        for raw in dump.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("NotificationRecord(") {
                if let current { records.append(current) }
                current = header(line)
                continue
            }
            guard current != nil else { continue }
            if current?.title == nil, let value = value(line, field: "android.title=") {
                current?.title = value
            } else if current?.text == nil, let value = value(line, field: "android.text=") {
                current?.text = value
            }
        }
        if let current { records.append(current) }
        return records
    }

    static func header(_ line: String) -> NotificationRecord? {
        guard let package = line.firstMatch(of: /\ pkg=(\S+)/)?.1, let key = line.firstMatch(of: /\ key=(.+?)(?:: Notification\(|\s*$)/)?.1
        else { return nil }
        let id = line.firstMatch(of: /\ id=(-?\d+)/).flatMap { Int($0.1) }
        let importance = line.firstMatch(of: /\ importance=(-?\d+)/).flatMap { Int($0.1) }
        return NotificationRecord(key: String(key), package: String(package), id: id, importance: importance,
                                  title: nil, text: nil)
    }

    /// `android.title=String (Hello)` → "Hello". `null` and empty values are nil.
    static func value(_ line: String, field: String) -> String? {
        guard line.hasPrefix(field) else { return nil }
        let rest = line.dropFirst(field.count)
        guard let open = rest.firstIndex(of: "(") else { return nil }
        var value = rest[rest.index(after: open)...]
        if value.hasSuffix(")") { value = value.dropLast() }
        let text = value.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || text == "null" ? nil : text
    }

    /// The record for an event: by key, else the newest one with the same package and id.
    public static func match(_ event: NotificationEnqueue, in records: [NotificationRecord]) -> NotificationRecord? {
        records.first { $0.key == event.key } ?? records.first { $0.package == event.package && $0.id == event.id }
    }
}

/// A notification to show on the Mac. Its contents are never logged or written anywhere.
public struct MirroredNotification: Sendable, Equatable {
    public var deviceID: DeviceID
    public var deviceName: String
    public var package: String
    public var appName: String
    public var title: String?
    public var text: String?
    /// The Android record key, for replacing an earlier Mac notification of the same one.
    public var key: String

    public init(deviceID: DeviceID, deviceName: String, package: String, appName: String, title: String?, text: String?, key: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.package = package
        self.appName = appName
        self.title = title
        self.text = text
        self.key = key
    }

    /// "<App> · <Device>".
    public var macTitle: String { "\(appName) · \(deviceName)" }

    /// Turns a matched record into a notification to show, or nil when it should not be shown:
    /// below default importance, or with neither title nor text.
    public static func make(event: NotificationEnqueue, record: NotificationRecord?, deviceID: DeviceID, deviceName: String,
                            appName: String) -> MirroredNotification? {
        guard let record else { return nil }
        if let importance = record.importance, importance < NotificationRecord.minimumImportance { return nil }
        guard record.title != nil || record.text != nil else { return nil }
        return MirroredNotification(deviceID: deviceID, deviceName: deviceName, package: event.package, appName: appName,
                                    title: record.title, text: record.text, key: record.key)
    }
}

/// Remembers what was shown so the same notification with the same text is not shown twice (apps
/// re-post to update progress or timestamps). Holds a bounded number of recent keys.
public struct NotificationDeduplicator: Sendable {
    private var seen: [String: Int] = [:]
    private var order: [String] = []
    public let capacity: Int

    public init(capacity: Int = 256) {
        self.capacity = capacity
    }

    /// True the first time a key is seen with this title and text; false for a repeat.
    public mutating func isNew(_ notification: MirroredNotification) -> Bool {
        let id = notification.deviceID + "\u{1F}" + notification.key
        var hasher = Hasher()
        hasher.combine(notification.title)
        hasher.combine(notification.text)
        let digest = hasher.finalize()
        if seen[id] == digest { return false }
        if seen[id] == nil {
            order.append(id)
            if order.count > capacity { seen[order.removeFirst()] = nil }
        }
        seen[id] = digest
        return true
    }
}

public func oneTimeCode(_ message: String) -> String? {
    guard message.range(of: #"\b(code|otp|verification|passcode|pin)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
    let numbers = message.matches(of: /\b[0-9]{4,8}\b/)
    return numbers.count == 1 ? String(numbers[0].output) : nil
}
