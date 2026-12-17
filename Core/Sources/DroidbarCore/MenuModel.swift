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
    case rename(DeviceID)
    case forget(DeviceID)
    case mirrorAll
    case stopAllMirroring
    case addDeviceByIP
    case scanNetwork
    case openSettings
    case quit
    // Stage 2
    /// Opens the Pair window for the Device.
    case pair(DeviceID)
    case startEmulator(String, EmulatorStartMode)
    case stopEmulator(String)
    case simulator(String, SimulatorAction)
    case copyUDID(String)
    /// Prompts for a port and adds it to the Device's own list (nil: the shared list).
    case addPortReverse(DeviceID?)
    /// Removes a port from the Device's own list (nil: the shared list).
    case removePortReverse(DeviceID?, port: Int)
    /// Runs the Custom Command at this index in the config file.
    case runCustomCommand(index: Int, CommandSubject)
    // Stage 3
    /// Copies the screen to the clipboard as PNG.
    case screenshot(AndroidTarget)
    /// Starts a recording with the default Profile.
    case record(AndroidTarget)
    /// Ends the recording gracefully, so the file is finalized.
    case stopRecording(AndroidTarget)
    case mirrorEmulator(String)
    case stopEmulatorMirroring(String)
    // Stage 5
    /// Opens an app in an App Window; a nil package opens a Desktop.
    case openApp(DeviceID, package: String?)
    /// Opens the All Apps window for the Device.
    case showAllApps(DeviceID)
    /// Brings an open App Window to the front.
    case focusAppWindow(pid: Int32)
    case send(DeviceID, String)
    case grab(DeviceID, String)
    case developer(DeviceID, String)
    case background(DeviceID)
    case control(DeviceID, PhoneControl)
    case cameraZoom(DeviceID, CameraZoom)
    case media(DeviceID, MediaMode)
    case everyday30(DeviceID)
    case mute(DeviceID)
    case toggleNotifications(DeviceID)
    case useKeyboardAndMouse(DeviceID)
    case stopKeyboardAndMouse(DeviceID)
}

/// An SF Symbol shown before a menu row's title, with a meaning-carrying tint.
public struct MenuIcon: Hashable, Sendable {
    public enum Tint: Hashable, Sendable {
        /// The menu's own text colour.
        case plain
        /// Dimmed: something idle or unavailable.
        case dim
        /// Connected or running.
        case green
        /// Mirroring.
        case blue
        /// Recording, or destructive.
        case red
        /// Needs the user's attention.
        case orange
    }

    /// An Android app whose own icon is shown when it has been read from the Device.
    public struct App: Hashable, Sendable {
        public var device: DeviceID
        public var package: String

        public init(device: DeviceID, package: String) {
            self.device = device
            self.package = package
        }
    }

    /// The SF Symbol, also the fallback for an app whose icon has not been read.
    public var symbol: String
    public var tint: Tint
    /// Drawn bigger, for a two-line row that names a device.
    public var large: Bool
    public var app: App?

    public init(_ symbol: String, _ tint: Tint = .plain, large: Bool = false, app: App? = nil) {
        self.symbol = symbol
        self.tint = tint
        self.large = large
        self.app = app
    }
}

/// One menu row, independent of AppKit.
public struct MenuItemModel: Equatable, Sendable {
    public var title: String
    /// A second, smaller line under the title.
    public var subtitle: String?
    /// Short right-hand text shown as a badge, e.g. "Running" or "1080".
    public var detail: String?
    public var icon: MenuIcon?
    public var action: MenuAction?
    public var checked: Bool
    public var enabled: Bool
    public var children: [MenuEntry]?
    /// A key equivalent with ⌘ (for example "," for Settings…).
    public var keyEquivalent: String
    /// Shown as a large round button with `caption` under it, in a row with its tile neighbours:
    /// a Device's most used actions.
    public var tile = false
    /// The short label under a tile. Nil uses the title.
    public var caption: String?

    public init(_ title: String, subtitle: String? = nil, detail: String? = nil, icon: MenuIcon? = nil,
                action: MenuAction? = nil, checked: Bool = false, enabled: Bool = true,
                children: [MenuEntry]? = nil, keyEquivalent: String = "") {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.icon = icon
        self.action = action
        self.checked = checked
        self.enabled = enabled
        self.children = children
        self.keyEquivalent = keyEquivalent
    }
}

public enum MenuEntry: Equatable, Sendable {
    case separator
    /// A section title.
    case header(String)
    case item(MenuItemModel)

    /// A disabled informational row.
    public static func note(_ text: String, subtitle: String? = nil, icon: MenuIcon? = nil) -> MenuEntry {
        .item(MenuItemModel(text, subtitle: subtitle, icon: icon, enabled: false))
    }

    /// True when `other` has the same structure, so it can be applied to existing menu items in
    /// place without closing open submenus.
    public func hasSameShape(as other: MenuEntry) -> Bool {
        switch (self, other) {
        case (.separator, .separator), (.header, .header): return true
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

/// Builds the menu from a Snapshot, one function per section.
///
/// Rows that come and go with a Device's status are kept as one row whose title changes
/// ("Mirror" / "Stop Mirroring"), so a status change keeps the menu's shape and open submenus
/// stay open.
public enum MenuBuilder {
    public static func build(_ snapshot: Snapshot) -> [MenuEntry] {
        var sections: [[MenuEntry]] = []
        let warnings = warningsSection(snapshot)
        if !warnings.isEmpty { sections.append(warnings) }
        sections.append(devicesSection(snapshot))
        let virtual = virtualDevicesSection(snapshot)
        if !virtual.isEmpty { sections.append(virtual) }
        sections.append(actionsSection(snapshot))
        sections.append(appSection(snapshot))
        // Headers already separate the sections they start.
        var entries: [MenuEntry] = []
        for section in sections {
            if !entries.isEmpty, case .header? = section.first {} else if !entries.isEmpty { entries.append(.separator) }
            entries += section
        }
        return entries
    }

    static let warningIcon = MenuIcon("exclamationmark.triangle.fill", .orange)

    static func warningsSection(_ snapshot: Snapshot) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        if let problem = snapshot.configProblem {
            rows.append(.note("Config file has a problem", subtitle: problem, icon: warningIcon))
        }
        for tool in [Tool.adb, .scrcpy] where !snapshot.has(tool) {
            rows.append(.note("\(tool.rawValue) is missing", subtitle: tool.installHint, icon: warningIcon))
        }
        return rows
    }

    // MARK: Devices

    static func devicesSection(_ snapshot: Snapshot) -> [MenuEntry] {
        var rows: [MenuEntry] = [.header("Devices")]
        if snapshot.devices.isEmpty {
            rows.append(.note("No devices yet", subtitle: "Add one by IP, plug one in, or scan the network",
                              icon: MenuIcon("smartphone", .dim, large: true)))
        }
        for device in snapshot.devices {
            rows.append(.item(MenuItemModel(
                device.name,
                subtitle: statusLine(device),
                detail: device.battery?.label,
                icon: deviceIcon(device),
                action: snapshot.has(.adb) && device.isRemembered ? .primary(device.id) : nil,
                enabled: snapshot.has(.adb),
                children: deviceSubmenu(device, snapshot: snapshot)
            )))
        }
        if let activity = snapshot.activity {
            rows.append(.note(activity, icon: MenuIcon("dot.radiowaves.left.and.right", .dim)))
        }
        if let message = snapshot.message { rows.append(.note(message, icon: warningIcon)) }
        return rows
    }

    /// The Kind's symbol, tinted by what the Device is doing.
    static func deviceIcon(_ device: DeviceRow) -> MenuIcon {
        let symbol = device.kind == .tv ? "tv" : "smartphone"
        let tint: MenuIcon.Tint = switch device.status {
        case .mirroring: device.isRecording ? .red : .blue
        case .connected: .green
        case .unauthorized, .notPaired: .orange
        case .connecting, .offline, .notConnected, .pending: .dim
        }
        return MenuIcon(symbol, tint, large: true)
    }

    /// The line under a Device's name: what it is doing, then how it is reached.
    static func statusLine(_ device: DeviceRow) -> String {
        let ip = device.address.map { AdbParser.splitAddress($0)?.0 ?? $0 }
        let state: String = switch device.status {
        case .mirroring: device.isStopping ? "Stopping" : device.isRecording ? "Recording" : "Mirroring"
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .unauthorized: "Allow debugging on the device"
        case .notPaired: "Needs pairing"
        case .offline: "Offline"
        case .notConnected: "Not connected"
        case .pending: "Never connected"
        }
        let via: String? = device.status.isConnected ? device.route?.label : ip
        return [state, via].compactMap { $0 }.joined(separator: " · ")
    }

    /// A Device's page: its info, the four most used actions as tiles, then what the Device can be
    /// used as, what can be done to it, and its settings, each group behind one row.
    public static func deviceSubmenu(_ device: DeviceRow, snapshot: Snapshot) -> [MenuEntry] {
        let id = device.id
        let adb = snapshot.has(.adb)
        let scrcpy = snapshot.has(.scrcpy)
        let connected = device.status.isConnected
        let mirroring = device.status == .mirroring
        var rows: [MenuEntry] = []

        var info = [device.address ?? device.adbSerial, device.serial.map { "Serial \($0)" }].compactMap { $0 }
        if !device.isRemembered { info.append("Not remembered yet") }
        if !info.isEmpty { rows.append(.note(info.joined(separator: " · "))) }

        func tile(_ entry: MenuEntry, _ caption: String) -> MenuEntry {
            guard case var .item(model) = entry else { return entry }
            model.tile = true
            model.caption = caption
            return .item(model)
        }
        let screenshot = MenuEntry.item(MenuItemModel("Screenshot to Clipboard", icon: MenuIcon("camera"),
                                                      action: .screenshot(.device(id)), enabled: adb && connected))
        guard device.isRemembered else {
            rows.append(tile(screenshot, "Screenshot"))
            rows.append(.header("Connection"))
            rows.append(connectItem(device, adb: adb))
            return rows
        }

        // One tile for Mirror and Stop Mirroring.
        if mirroring, !device.isRecording {
            rows.append(tile(.item(MenuItemModel(device.isStopping ? "Stopping…" : "Stop Mirroring",
                                                 icon: MenuIcon("stop.fill", .blue), action: .stopMirroring(id),
                                                 enabled: !device.isStopping)), device.isStopping ? "Stopping…" : "Stop"))
        } else {
            rows.append(tile(.item(MenuItemModel("Mirror", detail: device.defaultProfile,
                                                 icon: MenuIcon("rectangle.on.rectangle"), action: .primary(id),
                                                 enabled: scrcpy && adb && !mirroring && device.status != .connecting)), "Mirror"))
        }
        rows.append(tile(openAppItem(device, snapshot: snapshot), "Apps"))
        rows.append(tile(screenshot, "Screenshot"))
        let record = recordItem(.device(id), recording: device.isRecording, stopping: device.isStopping,
                                canStart: scrcpy && adb && !mirroring && device.status != .connecting)
        rows.append(tile(record, device.isRecording ? (device.isStopping ? "Finishing…" : "Stop") : "Record"))

        let profileRows: [MenuEntry] = snapshot.profiles.map { profile in
            .item(MenuItemModel(profile.name, subtitle: profile.description, icon: profile.icon.map { MenuIcon($0) },
                                action: .mirror(id, profile: profile.name), checked: profile.name == device.defaultProfile,
                                enabled: scrcpy && adb))
        }
        rows.append(.item(MenuItemModel("Mirror With", icon: MenuIcon("rectangle.stack"),
                                        enabled: scrcpy && adb && !mirroring, children: profileRows)))

        rows.append(.header("Use As"))
        let sound: [MenuEntry] = [MediaMode.listen, .output, .mic].map { mode in
            .item(MenuItemModel(mode.title, subtitle: mode.explanation, icon: MenuIcon(mode == .mic ? "mic" : "speaker.wave.2"),
                                action: .media(id, mode)))
        }
        rows.append(.item(MenuItemModel("Sound", subtitle: "Hear the Device on this Mac",
                                        icon: MenuIcon("speaker.wave.2"), enabled: connected && scrcpy && adb && !mirroring,
                                        children: sound)))
        let cameras: [MenuEntry] = [MediaMode.front, .back, .torch, .zoom, .cameraRecord, .webcam].map { mode in
            if mode == .zoom {
                let levels: [MenuEntry] = CameraZoom.allCases.map { zoom in
                    .item(MenuItemModel("\(zoom.rawValue)×", action: .cameraZoom(id, zoom), checked: device.cameraZoom == zoom))
                }
                return .item(MenuItemModel("Zoom", detail: "\(device.cameraZoom.rawValue)×", icon: MenuIcon("plus.magnifyingglass"),
                                           children: levels))
            }
            return .item(MenuItemModel(mode.title, icon: MenuIcon(mode == .cameraRecord ? "record.circle" : mode == .webcam ? "web.camera" : "camera"),
                                       action: .media(id, mode)))
        }
        rows.append(.item(MenuItemModel("Camera", subtitle: "The Device's camera in a window",
                                        icon: MenuIcon("camera"), enabled: connected && scrcpy && adb && !mirroring,
                                        children: cameras)))
        rows.append(keyboardAndMouseItem(device, snapshot: snapshot))

        rows.append(.header("Device"))
        let controls: [MenuEntry] = PhoneControl.allCases.map { control in
            .item(MenuItemModel(control.details.0, icon: MenuIcon(control.details.1), action: .control(id, control)))
        }
        rows.append(.item(MenuItemModel("Phone Controls", icon: MenuIcon("switch.2"), enabled: connected && adb, children: controls)))
        rows.append(.item(MenuItemModel("Send to Device", icon: MenuIcon("paperplane"), enabled: connected && adb, children: [
            .item(MenuItemModel("Open Clipboard Link", icon: MenuIcon("link"), action: .send(id, "link"))),
            .item(MenuItemModel("Type Clipboard Text", icon: MenuIcon("keyboard"), action: .send(id, "text"))),
            .item(MenuItemModel("Send File…", icon: MenuIcon("doc"), action: .send(id, "file")))
        ])))
        rows.append(.item(MenuItemModel("Grab from Device", icon: MenuIcon("square.and.arrow.down"), enabled: connected && adb, children: [
            .item(MenuItemModel("Copy Latest Photo", icon: MenuIcon("photo"), action: .grab(id, "photo"))),
            .item(MenuItemModel("Copy Latest Screenshot", icon: MenuIcon("camera.viewfinder"), action: .grab(id, "screenshot")))
        ])))
        rows.append(.item(MenuItemModel("Record in Background…", icon: MenuIcon("video.slash"), action: .background(id),
                                        enabled: connected && scrcpy && adb && !mirroring)))

        rows.append(.header("Settings"))
        rows.append(.item(MenuItemModel("Mirroring Options", detail: device.defaultProfile, icon: MenuIcon("slider.horizontal.3"),
                                        children: mirroringOptions(device, snapshot: snapshot))))
        rows.append(.item(MenuItemModel("Notifications", detail: device.notifications ? "On" : "Off", icon: MenuIcon("bell"), children: [
            notificationsItem(device, snapshot: snapshot),
            .item(MenuItemModel("Mute Notifications from Apps…", icon: MenuIcon("bell.slash"), action: .mute(id))),
        ])))
        rows.append(.item(MenuItemModel("Connection", detail: connected ? device.route?.label : nil,
                                        icon: MenuIcon("wifi"), children: connectionRows(device, adb: adb))))
        rows.append(.item(MenuItemModel("Developer Tools", icon: MenuIcon("hammer"), enabled: connected && adb, children: [
            .item(MenuItemModel("Open Deep Link…", icon: MenuIcon("link"), action: .developer(id, "link"))),
            .item(MenuItemModel("Toggle Dark Mode", icon: MenuIcon("circle.lefthalf.filled"), action: .developer(id, "dark"))),
            .item(MenuItemModel("Clean Status Bar", icon: MenuIcon("rectangle.topthird.inset.filled"), action: .developer(id, "clean"))),
            .item(MenuItemModel("Restore Status Bar", icon: MenuIcon("arrow.uturn.backward"), action: .developer(id, "restore"))),
            .item(MenuItemModel("Live App Log…", icon: MenuIcon("terminal"), action: .developer(id, "log"))),
            .separator,
            .item(MenuItemModel("Clear App Data…", icon: MenuIcon("eraser"), action: .developer(id, "clear"))),
            .item(MenuItemModel("Uninstall App…", icon: MenuIcon("trash"), action: .developer(id, "uninstall")))
        ])))
        if let commands = customCommandsItem(snapshot, .device(id)) { rows.append(commands) }

        rows.append(.separator)
        rows.append(.item(MenuItemModel("Rename…", icon: MenuIcon("pencil"), action: .rename(id))))
        rows.append(.item(MenuItemModel("Forget…", icon: MenuIcon("trash"), action: .forget(id))))
        return rows
    }

    /// "Mirroring Options ▸": the default Profile, the resolution cap and the switches.
    static func mirroringOptions(_ device: DeviceRow, snapshot: Snapshot) -> [MenuEntry] {
        let id = device.id
        var rows: [MenuEntry] = []
        let defaultRows: [MenuEntry] = snapshot.profiles.map { profile in
            .item(MenuItemModel(profile.name, subtitle: profile.description, icon: profile.icon.map { MenuIcon($0) },
                                action: .setDefaultProfile(id, profile: profile.name),
                                checked: profile.name == device.defaultProfile))
        }
        rows.append(.item(MenuItemModel("Default Profile", detail: device.defaultProfile,
                                        icon: MenuIcon("star"), children: defaultRows)))
        let o = device.overrides
        var sizeRows: [MenuEntry] = [.item(MenuItemModel("Profile Default", action: .setMaxSize(id, nil), checked: o.maxSize == nil))]
        sizeRows += MirrorOverrides.maxSizeChoices.map { size in
            .item(MenuItemModel("\(size)p", action: .setMaxSize(id, size), checked: o.maxSize == size))
        }
        rows.append(.item(MenuItemModel("Resolution", detail: o.maxSize.map { "\($0)p" } ?? "Profile",
                                        icon: MenuIcon("arrow.up.left.and.arrow.down.right"), children: sizeRows)))
        rows.append(.separator)
        // Checked as Mirroring would run: the default Profile, then this Device's override.
        let e = device.effective
        func note(_ which: MirrorOverrides.Switch) -> String? { o[which] == nil ? nil : "Changed for this Device" }
        rows.append(.item(MenuItemModel("Audio", subtitle: note(.audio), icon: MenuIcon("speaker.wave.2"),
                                        action: .toggleAudio(id), checked: e.audio)))
        rows.append(.item(MenuItemModel("Always on Top", subtitle: note(.alwaysOnTop), icon: MenuIcon("pin"),
                                        action: .toggleAlwaysOnTop(id), checked: e.alwaysOnTop)))
        rows.append(.item(MenuItemModel("Turn Device Screen Off", subtitle: note(.screenOff), icon: MenuIcon("moon"),
                                        action: .toggleScreenOff(id), checked: e.screenOff)))
        rows.append(.item(MenuItemModel("Keep Device Awake", subtitle: note(.stayAwake), icon: MenuIcon("sun.max"),
                                        action: .toggleStayAwake(id), checked: e.stayAwake)))
        rows.append(.item(MenuItemModel("30 fps for Everyday", subtitle: "Less work for the Device", icon: MenuIcon("speedometer"),
                                        action: .everyday30(id), checked: device.everyday30)))
        return rows
    }

    /// One row for Connect and Disconnect.
    static func connectItem(_ device: DeviceRow, adb: Bool) -> MenuEntry {
        let id = device.id
        if device.status.isConnected || device.status == .unauthorized || device.status == .offline {
            let usbOnly = device.route == .usb
            return .item(MenuItemModel(usbOnly ? "Connected by USB" : "Disconnect",
                                       icon: MenuIcon(usbOnly ? "cable.connector" : "wifi.slash"),
                                       action: usbOnly ? nil : .disconnect(id), enabled: adb && !usbOnly))
        }
        return .item(MenuItemModel(device.status == .connecting ? "Connecting…" : "Connect", icon: MenuIcon("wifi"),
                                   action: .connect(id),
                                   enabled: adb && device.address != nil && device.status != .connecting))
    }

    /// "Connection ▸" for a Known Device.
    static func connectionRows(_ device: DeviceRow, adb: Bool) -> [MenuEntry] {
        let id = device.id
        var rows: [MenuEntry] = [connectItem(device, adb: adb)]
        // Always present so a change of status keeps the shape; a Connected Device needs no pairing.
        rows.append(.item(MenuItemModel("Pair…", icon: MenuIcon("link"), action: .pair(id), enabled: adb && !device.status.isConnected)))
        rows.append(.separator)
        rows.append(.item(MenuItemModel("Auto-connect", icon: MenuIcon("bolt"),
                                        action: .toggleAutoConnect(id), checked: device.autoConnect)))
        if !device.isPending {
            rows.append(.item(MenuItemModel("Pinned Port", subtitle: "Stay reachable on port 5555 until it restarts",
                                            icon: MenuIcon("mappin"),
                                            action: .togglePinnedPort(id), checked: device.pinnedPort)))
        }
        rows.append(portReversesItem(device.portReverses, owner: id, canAdd: true))
        return rows
    }

    /// "Open App ▸": open App Windows (checked; clicking brings one forward), pinned apps, up to 5
    /// recent ones, then "All Apps…" and "New Desktop".
    static func openAppItem(_ device: DeviceRow, snapshot: Snapshot) -> MenuEntry {
        let id = device.id
        let usable = snapshot.has(.adb) && snapshot.has(.scrcpy) && device.status != .connecting
        let open = snapshot.appWindows(for: id)
        var children: [MenuEntry] = open.map { window in
            .item(MenuItemModel(window.isClosing ? "Closing \(window.title)…" : window.title,
                                icon: MenuIcon(window.package == nil ? "macwindow" : "app",
                                               app: window.package.map { .init(device: id, package: $0) }),
                                action: .focusAppWindow(pid: window.pid), checked: true, enabled: !window.isClosing))
        }
        if !open.isEmpty { children.append(.separator) }
        let pinned: [MenuEntry] = device.pinnedApps.map { app in
            .item(MenuItemModel(app.name, icon: MenuIcon("star.fill", app: .init(device: id, package: app.package)), action: .openApp(id, package: app.package), enabled: usable))
        }
        let recent: [MenuEntry] = device.recentApps.map { app in
            .item(MenuItemModel(app.name, icon: MenuIcon("clock", app: .init(device: id, package: app.package)), action: .openApp(id, package: app.package), enabled: usable))
        }
        children += pinned + recent
        if !pinned.isEmpty || !recent.isEmpty { children.append(.separator) }
        children.append(.item(MenuItemModel("All Apps…", icon: MenuIcon("square.grid.2x2"), action: .showAllApps(id),
                                            enabled: usable)))
        children.append(.item(MenuItemModel("New Desktop", subtitle: "An empty screen to open apps on",
                                            icon: MenuIcon("macwindow.badge.plus"), action: .openApp(id, package: nil),
                                            enabled: usable)))
        return .item(MenuItemModel("Open App", detail: open.isEmpty ? nil : "\(open.count)", icon: MenuIcon("square.on.square"),
                                   enabled: usable, children: children))
    }

    /// "Use Mac Keyboard & Mouse" or, while it runs, "Stop Keyboard & Mouse". Needs USB.
    static func keyboardAndMouseItem(_ device: DeviceRow, snapshot: Snapshot) -> MenuEntry {
        let id = device.id
        switch device.keyboardAndMouse {
        case .running?:
            return .item(MenuItemModel("Stop Keyboard & Mouse", icon: MenuIcon("keyboard.fill", .blue),
                                       action: .stopKeyboardAndMouse(id)))
        case .stopping?:
            return .item(MenuItemModel("Stopping Keyboard & Mouse…", icon: MenuIcon("keyboard", .dim), enabled: false))
        case nil:
            let usb = device.status.isConnected && device.route == .usb
            return .item(MenuItemModel("Use Mac Keyboard & Mouse", subtitle: usb ? nil : "Connect by USB to use this",
                                       icon: MenuIcon("keyboard"), action: .useKeyboardAndMouse(id),
                                       enabled: usb && snapshot.has(.scrcpy)))
        }
    }

    /// "Show Notifications on Mac", with a hint when macOS does not allow Droidbar's notifications.
    static func notificationsItem(_ device: DeviceRow, snapshot: Snapshot) -> MenuEntry {
        let subtitle: String? = if device.notifications && snapshot.macNotificationsDenied {
            "Allow Droidbar in System Settings › Notifications"
        } else if device.notifications && !device.status.isConnected {
            "Starts when the Device is connected"
        } else {
            nil
        }
        return .item(MenuItemModel("Show Notifications on Mac", subtitle: subtitle,
                                   icon: MenuIcon(device.notifications && snapshot.macNotificationsDenied ? "bell.slash" : "bell"),
                                   action: .toggleNotifications(device.id), checked: device.notifications,
                                   enabled: snapshot.has(.adb)))
    }

    /// "Record" or, while recording, "Stop Recording". One row either way, so the menu keeps its shape.
    /// scrcpy may take a while to finish the file after Stop, so the row says so meanwhile.
    static func recordItem(_ target: AndroidTarget, recording: Bool, stopping: Bool, canStart: Bool) -> MenuEntry {
        switch (recording, stopping) {
        case (true, true):
            .item(MenuItemModel("Finishing Recording…", icon: MenuIcon("record.circle", .dim), enabled: false))
        case (true, false):
            .item(MenuItemModel("Stop Recording", detail: "REC", icon: MenuIcon("stop.circle.fill", .red),
                                action: .stopRecording(target)))
        default:
            .item(MenuItemModel("Record", icon: MenuIcon("record.circle"), action: .record(target), enabled: canStart))
        }
    }

    /// "Port Reverses ▸": each wanted or active reverse, checked when active. A Device's own
    /// entries are removed by clicking them; shared ones are edited in Settings.
    static func portReversesItem(_ reverses: [PortReverseRow], owner: DeviceID?, canAdd: Bool) -> MenuEntry {
        var children: [MenuEntry] = reverses.map { r in
            let removable = r.source == .device && owner != nil
            let subtitle: String = switch r.source {
            case .shared: "Shared with every device"
            case .device: "This device only. Click to remove"
            case .other: "Set outside Droidbar"
            }
            return .item(MenuItemModel(r.title, subtitle: subtitle,
                                       action: removable ? .removePortReverse(owner, port: r.devicePort) : nil,
                                       checked: r.active, enabled: removable))
        }
        if children.isEmpty {
            children.append(.note("None", subtitle: "A port on the device that reaches the same port on this Mac"))
        }
        if canAdd {
            children.append(.separator)
            children.append(.item(MenuItemModel("Add Port…", icon: MenuIcon("plus"), action: .addPortReverse(owner))))
        }
        let active = reverses.filter(\.active).count
        return .item(MenuItemModel("Port Reverses", detail: active > 0 ? "\(active)" : nil,
                                   icon: MenuIcon("arrow.left.arrow.right"), children: children))
    }

    /// "Custom Commands ▸" with the commands whose target matches, or nil when none do.
    static func customCommandsItem(_ snapshot: Snapshot, _ subject: CommandSubject) -> MenuEntry? {
        let indices = CustomCommand.matching(snapshot.customCommands, subject)
        guard !indices.isEmpty else { return nil }
        let children: [MenuEntry] = indices.map { i in
            .item(MenuItemModel(snapshot.customCommands[i].name, action: .runCustomCommand(index: i, subject)))
        }
        return .item(MenuItemModel("Custom Commands", icon: MenuIcon("terminal"), children: children))
    }

    // MARK: Virtual Devices

    /// The "Virtual Devices" header, emulators, recent simulators and "More Simulators ▸". A missing
    /// emulator or Xcode becomes one disabled hint row instead of its part.
    static func virtualDevicesSection(_ snapshot: Snapshot) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        if snapshot.has(.emulator) {
            rows += snapshot.emulators.map { emulatorRow($0, snapshot: snapshot) }
        } else {
            rows.append(.note("Android emulator is missing", subtitle: Tool.emulator.installHint,
                              icon: MenuIcon("smartphone", .dim)))
        }
        switch snapshot.simulatorsAvailable {
        case true?:
            let (recent, more) = SimulatorList.split(snapshot.simulators)
            rows += recent.map { simulatorRow($0, snapshot: snapshot) }
            if !more.isEmpty {
                var children: [MenuEntry] = []
                for group in more {
                    children.append(.header(group.runtime))
                    children += group.simulators.map { simulatorRow($0, snapshot: snapshot) }
                }
                rows.append(.item(MenuItemModel("More Simulators", icon: MenuIcon("ellipsis.circle", .dim), children: children)))
            }
        case false?:
            rows.append(.note("iOS simulators need Xcode", subtitle: "Install it from the App Store",
                              icon: MenuIcon("iphone", .dim)))
        case nil:
            break
        }
        guard !rows.isEmpty else { return [] }
        return [.header("Virtual Devices")] + rows
    }

    static func emulatorRow(_ emulator: EmulatorRow, snapshot: Snapshot) -> MenuEntry {
        let name = emulator.name
        let stopped = emulator.status == .stopped
        let running = emulator.status == .running
        let adb = snapshot.has(.adb)
        let canMirror = running && adb && snapshot.has(.scrcpy)
        var children: [MenuEntry] = [
            .note(["Android emulator", emulator.adbSerial].compactMap { $0 }.joined(separator: " · ")),
        ]
        // One row for Start and Stop.
        if stopped {
            children.append(.item(MenuItemModel("Start", icon: MenuIcon("play.fill"), action: .startEmulator(name, .normal))))
        } else {
            children.append(.item(MenuItemModel(running ? "Stop" : emulator.status.label, icon: MenuIcon("stop.fill"),
                                                action: .stopEmulator(name), enabled: running && adb)))
        }
        children.append(.item(MenuItemModel("Cold Boot", subtitle: "Start without the saved state",
                                            icon: MenuIcon("snowflake"), action: .startEmulator(name, .coldBoot), enabled: stopped)))
        children.append(.separator)
        if emulator.isMirroring, !emulator.isRecording {
            children.append(.item(MenuItemModel(emulator.isStopping ? "Stopping…" : "Stop Mirroring", icon: MenuIcon("stop.fill"),
                                                action: .stopEmulatorMirroring(name), enabled: !emulator.isStopping)))
        } else {
            children.append(.item(MenuItemModel("Mirror", icon: MenuIcon("rectangle.on.rectangle"),
                                                action: .mirrorEmulator(name), enabled: canMirror && !emulator.isMirroring)))
        }
        children.append(recordItem(.emulator(name), recording: emulator.isRecording, stopping: emulator.isStopping,
                                   canStart: canMirror && !emulator.isMirroring))
        children.append(.item(MenuItemModel("Screenshot to Clipboard", icon: MenuIcon("camera"),
                                            action: .screenshot(.emulator(name)), enabled: running && adb)))
        children.append(.separator)
        children.append(portReversesItem(emulator.portReverses, owner: nil, canAdd: false))
        if let commands = customCommandsItem(snapshot, .emulator(name)) { children.append(commands) }
        children += [.separator, .item(MenuItemModel("Wipe Data…", icon: MenuIcon("trash"),
                                                     action: .startEmulator(name, .wipeData), enabled: stopped))]
        let (detail, tint): (String?, MenuIcon.Tint) = switch emulator.status {
        case .running: emulator.isRecording ? ("Recording", .red) : emulator.isMirroring ? ("Mirroring", .blue) : ("Running", .green)
        case .stopped: (nil, .plain)
        default: (emulator.status.label, .dim)
        }
        return .item(MenuItemModel(name, detail: detail, icon: MenuIcon("smartphone", tint), children: children))
    }

    /// The symbol for a simulator, from its name.
    static func simulatorSymbol(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("watch") { return "applewatch" }
        if lower.contains("apple tv") { return "appletv" }
        if lower.contains("vision") { return "visionpro" }
        return "iphone"
    }

    static func simulatorRow(_ sim: SimulatorRow, snapshot: Snapshot) -> MenuEntry {
        let udid = sim.udid
        var children: [MenuEntry] = [.note("\(sim.runtime) · \(sim.state)")]
        // One row for Boot and Shut Down.
        if sim.isBooted {
            children.append(.item(MenuItemModel("Shut Down", icon: MenuIcon("stop.fill"), action: .simulator(udid, .shutDown))))
        } else {
            children.append(.item(MenuItemModel(sim.isShutdown ? "Boot" : sim.state + "…", icon: MenuIcon("play.fill"),
                                                action: .simulator(udid, .boot), enabled: sim.isShutdown)))
        }
        children.append(.item(MenuItemModel("Open Simulator", icon: MenuIcon("macwindow"), action: .simulator(udid, .open))))
        children.append(.item(MenuItemModel("Copy UDID", icon: MenuIcon("doc.on.doc"), action: .copyUDID(udid))))
        if let commands = customCommandsItem(snapshot, .simulator(udid)) { children.append(commands) }
        children += [.separator, .item(MenuItemModel("Erase…", icon: MenuIcon("trash"),
                                                     action: .simulator(udid, .erase), enabled: sim.isShutdown))]
        let (detail, tint): (String?, MenuIcon.Tint) =
            sim.isBooted ? ("Booted", .green) : sim.isShutdown ? (nil, .plain) : (sim.state, .dim)
        return .item(MenuItemModel(sim.name, detail: detail, icon: MenuIcon(simulatorSymbol(sim.name), tint), children: children))
    }

    // MARK: Bottom sections

    static func actionsSection(_ snapshot: Snapshot) -> [MenuEntry] {
        let canMirror = snapshot.has(.adb) && snapshot.has(.scrcpy)
        let idle = snapshot.devices.contains { $0.status == .connected && $0.isRemembered }
        // One row: Mirror All while a Connected Device is not Mirroring, otherwise Stop All Mirroring.
        let mirrorRow: MenuEntry = if !idle, snapshot.anyMirroring {
            .item(MenuItemModel("Stop All Mirroring", icon: MenuIcon("stop.fill"), action: .stopAllMirroring))
        } else {
            .item(MenuItemModel("Mirror All", icon: MenuIcon("rectangle.on.rectangle"), action: .mirrorAll,
                                enabled: canMirror && idle))
        }
        let scanning = snapshot.activity != nil
        return [
            mirrorRow,
            .item(MenuItemModel("Add Device…", icon: MenuIcon("plus"), action: .addDeviceByIP)),
            .item(MenuItemModel(scanning ? "Scanning…" : "Scan Network", icon: MenuIcon("dot.radiowaves.left.and.right"),
                                action: .scanNetwork, enabled: snapshot.has(.adb) && !scanning)),
        ]
    }

    static func appSection(_ snapshot: Snapshot) -> [MenuEntry] {
        [
            .item(MenuItemModel("Settings…", icon: MenuIcon("gearshape"), action: .openSettings, keyEquivalent: ",")),
            .item(MenuItemModel("Quit Droidbar", icon: MenuIcon("power"), action: .quit, keyEquivalent: "q")),
        ]
    }
}
