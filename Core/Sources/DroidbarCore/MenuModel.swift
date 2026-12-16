import Foundation

/// Something a menu item does. The app maps each case to a `DeviceManager` call or a dialog.
public enum MenuAction: Hashable, Sendable {
    /// Clicking a Device row: connect then mirror, mirror, or bring its window to the front.
    case primary(DeviceID)
    case connect(DeviceID)
    case disconnect(DeviceID)
    case mirror(DeviceID, profile: String?)
    case stopMirroring(DeviceID)
    case setDefaultProfile(DeviceID, profile: String)
    case setMaxSize(DeviceID, Int?)
    case toggleAudio(DeviceID)
    case toggleAlwaysOnTop(DeviceID)
    case toggleScreenOff(DeviceID)
    case toggleStayAwake(DeviceID)
    case togglePinnedPort(DeviceID)
    case toggleAutoConnect(DeviceID)
    case setKind(DeviceID, Kind?)
    case rename(DeviceID)
    case forget(DeviceID)
    case mirrorAll
    case stopAllMirroring
    case addDeviceByIP
    case scanNetwork
    case openConfigFile
    case quit
}

/// One menu row, independent of AppKit.
public struct MenuItemModel: Equatable, Sendable {
    public var title: String
    /// Right-hand text, e.g. "● Mirroring".
    public var detail: String?
    public var action: MenuAction?
    public var checked: Bool
    public var enabled: Bool
    public var bold: Bool
    public var indented: Bool
    public var children: [MenuEntry]?

    public init(_ title: String, detail: String? = nil, action: MenuAction? = nil, checked: Bool = false,
                enabled: Bool = true, bold: Bool = false, indented: Bool = false, children: [MenuEntry]? = nil) {
        self.title = title
        self.detail = detail
        self.action = action
        self.checked = checked
        self.enabled = enabled
        self.bold = bold
        self.indented = indented
        self.children = children
    }
}

public enum MenuEntry: Equatable, Sendable {
    case separator
    case item(MenuItemModel)

    /// A disabled informational row.
    public static func note(_ text: String) -> MenuEntry { .item(MenuItemModel(text, enabled: false)) }

    /// True when `other` has the same structure, so it can be applied to existing menu items in
    /// place without closing open submenus.
    public func hasSameShape(as other: MenuEntry) -> Bool {
        switch (self, other) {
        case (.separator, .separator): return true
        case let (.item(a), .item(b)):
            switch (a.children, b.children) {
            case (nil, nil): return true
            case let (x?, y?): return MenuEntry.sameShape(x, y)
            default: return false
            }
        default: return false
        }
    }

    public static func sameShape(_ a: [MenuEntry], _ b: [MenuEntry]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.hasSameShape(as: $1) }
    }
}

/// Builds the menu from a Snapshot. Each section is its own function so later stages can add
/// sections (Virtual Devices) and Device submenu items (Pair…, Port Reverses, Custom Commands).
public enum MenuBuilder {
    public static func build(_ snapshot: Snapshot) -> [MenuEntry] {
        var sections: [[MenuEntry]] = []
        let warnings = warningsSection(snapshot)
        if !warnings.isEmpty { sections.append(warnings) }
        sections.append(devicesSection(snapshot))
        sections.append(actionsSection(snapshot))
        sections.append(appSection(snapshot))
        return Array(sections.joined(separator: [MenuEntry.separator]))
    }

    static func warningsSection(_ snapshot: Snapshot) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        if let problem = snapshot.configProblem { rows.append(.note("⚠︎ " + problem)) }
        for tool in [Tool.adb, .scrcpy] where !snapshot.has(tool) {
            rows.append(.note(tool.installHint))
        }
        return rows
    }

    static func devicesSection(_ snapshot: Snapshot) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        if snapshot.devices.isEmpty {
            rows.append(.note("No devices"))
        }
        for device in snapshot.devices {
            rows.append(.item(MenuItemModel(
                device.name,
                detail: statusDetail(device),
                action: snapshot.has(.adb) && device.isRemembered ? .primary(device.id) : nil,
                enabled: snapshot.has(.adb),
                children: deviceSubmenu(device, snapshot: snapshot)
            )))
        }
        if let activity = snapshot.activity { rows.append(.note(activity)) }
        if let message = snapshot.message { rows.append(.note(message)) }
        return rows
    }

    static func statusDetail(_ device: DeviceRow) -> String {
        switch device.status {
        case .mirroring: "● " + device.statusText
        case .connected: "● " + device.statusText
        case .pending: device.statusText
        default: "○ " + device.statusText
        }
    }

    public static func deviceSubmenu(_ device: DeviceRow, snapshot: Snapshot) -> [MenuEntry] {
        let id = device.id
        let adb = snapshot.has(.adb)
        let scrcpy = snapshot.has(.scrcpy)
        var rows: [MenuEntry] = []

        // Connection
        var info = [device.address ?? device.adbSerial, device.serial.map { "Serial \($0)" }].compactMap { $0 }
        if !device.isRemembered { info.append("Not remembered yet") }
        if !info.isEmpty { rows.append(.note(info.joined(separator: " · "))) }
        if device.status.isConnected || device.status == .unauthorized || device.status == .offline {
            let usbOnly = device.route == .usb
            rows.append(.item(MenuItemModel(usbOnly ? "Connected by USB" : "Disconnect",
                                            action: usbOnly ? nil : .disconnect(id), enabled: adb && !usbOnly)))
        } else {
            rows.append(.item(MenuItemModel("Connect", action: .connect(id),
                                            enabled: adb && device.address != nil && device.status != .connecting)))
        }

        guard device.isRemembered else { return rows }

        // Mirroring
        rows.append(.separator)
        // Always present so a change of status keeps the menu's shape and open submenus stay open.
        rows.append(.item(MenuItemModel("Stop Mirroring", action: .stopMirroring(id), enabled: device.status == .mirroring)))
        let profileRows: [MenuEntry] = snapshot.profiles.map { name in
            .item(MenuItemModel(name, action: .mirror(id, profile: name), checked: name == device.defaultProfile,
                                enabled: scrcpy && adb))
        }
        let defaultRows: [MenuEntry] = snapshot.profiles.map { name in
            .item(MenuItemModel(name, action: .setDefaultProfile(id, profile: name), checked: name == device.defaultProfile))
        }
        rows.append(.item(MenuItemModel("Mirror with", enabled: scrcpy && adb, children: profileRows)))
        rows.append(.item(MenuItemModel("Default Profile", children: defaultRows)))

        let o = device.overrides
        var sizeRows: [MenuEntry] = [.item(MenuItemModel("Profile default", action: .setMaxSize(id, nil), checked: o.maxSize == nil))]
        sizeRows += MirrorOverrides.maxSizeChoices.map { size in
            .item(MenuItemModel("\(size)", action: .setMaxSize(id, size), checked: o.maxSize == size))
        }
        rows.append(.item(MenuItemModel("Resolution Cap", detail: o.maxSize.map(String.init), children: sizeRows)))
        rows.append(.item(MenuItemModel("Audio", action: .toggleAudio(id), checked: o.audio)))
        rows.append(.item(MenuItemModel("Always on Top", action: .toggleAlwaysOnTop(id), checked: o.alwaysOnTop)))
        rows.append(.item(MenuItemModel("Screen Off", action: .toggleScreenOff(id), checked: o.screenOff)))
        rows.append(.item(MenuItemModel("Stay Awake", action: .toggleStayAwake(id), checked: o.stayAwake)))

        // Device settings
        rows.append(.separator)
        if !device.isPending {
            rows.append(.item(MenuItemModel("Pinned Port", action: .togglePinnedPort(id), checked: device.pinnedPort)))
        }
        rows.append(.item(MenuItemModel("Auto-connect", action: .toggleAutoConnect(id), checked: device.autoConnect)))
        let kindRows: [MenuEntry] = [
            .item(MenuItemModel("Detect", action: .setKind(id, nil), checked: !device.kindOverridden)),
        ] + Kind.allCases.map { kind in
            .item(MenuItemModel(kind.label, action: .setKind(id, kind), checked: device.kindOverridden && device.kind == kind))
        }
        rows.append(.item(MenuItemModel("Kind", detail: device.kind.label, children: kindRows)))
        rows.append(.separator)
        rows.append(.item(MenuItemModel("Rename…", action: .rename(id))))
        rows.append(.item(MenuItemModel("Forget", action: .forget(id))))
        return rows
    }

    static func actionsSection(_ snapshot: Snapshot) -> [MenuEntry] {
        let canMirror = snapshot.has(.adb) && snapshot.has(.scrcpy)
        let connectedNotMirroring = snapshot.devices.contains { $0.status == .connected && $0.isRemembered }
        return [
            .item(MenuItemModel("Mirror All", action: .mirrorAll, enabled: canMirror && connectedNotMirroring)),
            .item(MenuItemModel("Stop All Mirroring", action: .stopAllMirroring, enabled: snapshot.anyMirroring)),
            .item(MenuItemModel("Add Device by IP…", action: .addDeviceByIP)),
            .item(MenuItemModel("Scan Network…", action: .scanNetwork, enabled: snapshot.has(.adb) && snapshot.activity == nil)),
        ]
    }

    static func appSection(_ snapshot: Snapshot) -> [MenuEntry] {
        [
            .item(MenuItemModel("Open Config File", action: .openConfigFile)),
            .item(MenuItemModel("Quit Droidbar", action: .quit)),
        ]
    }
}
