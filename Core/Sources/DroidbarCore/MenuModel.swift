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
    /// A key equivalent with ⌘ (for example "," for Settings…).
    public var keyEquivalent: String

    public init(_ title: String, detail: String? = nil, action: MenuAction? = nil, checked: Bool = false,
                enabled: Bool = true, bold: Bool = false, indented: Bool = false, children: [MenuEntry]? = nil,
                keyEquivalent: String = "") {
        self.keyEquivalent = keyEquivalent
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
        let virtual = virtualDevicesSection(snapshot)
        if !virtual.isEmpty { sections.append(virtual) }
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
        case .mirroring: device.isRecording ? "● Recording" : "● " + device.statusText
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
        rows.append(.item(MenuItemModel("Screenshot to Clipboard", action: .screenshot(.device(id)),
                                        enabled: adb && device.status.isConnected)))

        guard device.isRemembered else { return rows }

        // Mirroring
        rows.append(.separator)
        // Always present so a change of status keeps the menu's shape and open submenus stay open.
        rows.append(.item(MenuItemModel(device.isStopping ? "Stopping…" : "Stop Mirroring", action: .stopMirroring(id),
                                        enabled: device.status == .mirroring && !device.isStopping)))
        let profileRows: [MenuEntry] = snapshot.profiles.map { name in
            .item(MenuItemModel(name, action: .mirror(id, profile: name), checked: name == device.defaultProfile,
                                enabled: scrcpy && adb))
        }
        let defaultRows: [MenuEntry] = snapshot.profiles.map { name in
            .item(MenuItemModel(name, action: .setDefaultProfile(id, profile: name), checked: name == device.defaultProfile))
        }
        rows.append(.item(MenuItemModel("Mirror with", enabled: scrcpy && adb, children: profileRows)))
        rows.append(recordItem(.device(id), recording: device.isRecording, stopping: device.isStopping,
                               canStart: scrcpy && adb && device.status != .mirroring && device.status != .connecting))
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
        rows.append(portReversesItem(device.portReverses, owner: id, canAdd: true))
        if let commands = customCommandsItem(snapshot, .device(id)) { rows.append(commands) }
        rows.append(.separator)
        rows.append(.item(MenuItemModel("Rename…", action: .rename(id))))
        // Always present so a change of status keeps the shape; a Connected Device needs no pairing.
        rows.append(.item(MenuItemModel("Pair…", action: .pair(id), enabled: adb && !device.status.isConnected)))
        rows.append(.item(MenuItemModel("Forget", action: .forget(id))))
        return rows
    }

    /// "Record" or, while recording, "Stop Recording". One row either way, so the menu keeps its shape.
    /// scrcpy may take a while to finish the file after Stop, so the row says so meanwhile.
    static func recordItem(_ target: AndroidTarget, recording: Bool, stopping: Bool, canStart: Bool) -> MenuEntry {
        switch (recording, stopping) {
        case (true, true): .item(MenuItemModel("Finishing Recording…", enabled: false))
        case (true, false): .item(MenuItemModel("Stop Recording", detail: "● REC", action: .stopRecording(target)))
        default: .item(MenuItemModel("Record", action: .record(target), enabled: canStart))
        }
    }

    /// "Port Reverses ▸": each wanted or active reverse, checked when active. A Device's own
    /// entries are removed by clicking them; shared ones are edited from the bottom section.
    static func portReversesItem(_ reverses: [PortReverseRow], owner: DeviceID?, canAdd: Bool) -> MenuEntry {
        var children: [MenuEntry] = reverses.map { r in
            let removable = r.source == .device && owner != nil
            let detail: String = switch r.source {
            case .shared: "shared"
            case .device: "this device"
            case .other: "set elsewhere"
            }
            return .item(MenuItemModel(r.title, detail: detail,
                                       action: removable ? .removePortReverse(owner, port: r.devicePort) : nil,
                                       checked: r.active, enabled: removable))
        }
        if children.isEmpty { children.append(.note("None")) }
        if canAdd {
            children.append(.separator)
            children.append(.item(MenuItemModel("Add Port…", action: .addPortReverse(owner))))
        }
        let active = reverses.filter(\.active).count
        return .item(MenuItemModel("Port Reverses", detail: active > 0 ? "\(active)" : nil, children: children))
    }

    /// "Custom Commands ▸" with the commands whose target matches, or nil when none do.
    static func customCommandsItem(_ snapshot: Snapshot, _ subject: CommandSubject) -> MenuEntry? {
        let indices = CustomCommand.matching(snapshot.customCommands, subject)
        guard !indices.isEmpty else { return nil }
        let children: [MenuEntry] = indices.map { i in
            .item(MenuItemModel(snapshot.customCommands[i].name, action: .runCustomCommand(index: i, subject)))
        }
        return .item(MenuItemModel("Custom Commands", children: children))
    }

    // MARK: Virtual Devices

    /// The "Virtual Devices" header, emulators, recent simulators and "More simulators ▸". A missing
    /// emulator or Xcode becomes one disabled hint row instead of its part.
    static func virtualDevicesSection(_ snapshot: Snapshot) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        if snapshot.has(.emulator) {
            rows += snapshot.emulators.map { emulatorRow($0, snapshot: snapshot) }
        } else {
            rows.append(.item(MenuItemModel(Tool.emulator.installHint, enabled: false, indented: true)))
        }
        switch snapshot.simulatorsAvailable {
        case true?:
            let (recent, more) = SimulatorList.split(snapshot.simulators)
            rows += recent.map { simulatorRow($0, snapshot: snapshot, indented: true) }
            if !more.isEmpty {
                var children: [MenuEntry] = []
                for group in more {
                    children.append(.note(group.runtime))
                    children += group.simulators.map { simulatorRow($0, snapshot: snapshot, indented: true) }
                }
                rows.append(.item(MenuItemModel("More simulators", indented: true, children: children)))
            }
        case false?:
            rows.append(.item(MenuItemModel("iOS simulators need Xcode. Install it from the App Store",
                                            enabled: false, indented: true)))
        case nil:
            break
        }
        guard !rows.isEmpty else { return [] }
        return [.note("Virtual Devices")] + rows
    }

    static func emulatorRow(_ emulator: EmulatorRow, snapshot: Snapshot) -> MenuEntry {
        let name = emulator.name
        let stopped = emulator.status == .stopped
        let running = emulator.status == .running
        let adb = snapshot.has(.adb)
        var children: [MenuEntry] = [
            .note(["Android emulator", emulator.adbSerial].compactMap { $0 }.joined(separator: " · ")),
            .item(MenuItemModel("Start", action: .startEmulator(name, .normal), enabled: stopped)),
            .item(MenuItemModel("Cold Boot", action: .startEmulator(name, .coldBoot), enabled: stopped)),
            .item(MenuItemModel("Stop", action: .stopEmulator(name), enabled: running && adb)),
            .separator,
            .item(MenuItemModel("Mirror", action: .mirrorEmulator(name),
                                enabled: running && adb && snapshot.has(.scrcpy) && !emulator.isMirroring)),
            .item(MenuItemModel(emulator.isStopping ? "Stopping…" : "Stop Mirroring", action: .stopEmulatorMirroring(name),
                                enabled: emulator.isMirroring && !emulator.isStopping)),
            recordItem(.emulator(name), recording: emulator.isRecording, stopping: emulator.isStopping,
                       canStart: running && adb && snapshot.has(.scrcpy) && !emulator.isMirroring),
            .item(MenuItemModel("Screenshot to Clipboard", action: .screenshot(.emulator(name)), enabled: running && adb)),
            .separator,
            portReversesItem(emulator.portReverses, owner: nil, canAdd: false),
        ]
        if let commands = customCommandsItem(snapshot, .emulator(name)) { children.append(commands) }
        children += [.separator, .item(MenuItemModel("Wipe Data…", action: .startEmulator(name, .wipeData), enabled: stopped))]
        let detail: String? = switch emulator.status {
        case .running: emulator.isRecording ? "● Recording" : emulator.isMirroring ? "● Mirroring" : "▶ Running"
        case .stopped: nil
        default: emulator.status.label
        }
        return .item(MenuItemModel(name, detail: detail, indented: true, children: children))
    }

    static func simulatorRow(_ sim: SimulatorRow, snapshot: Snapshot, indented: Bool) -> MenuEntry {
        let udid = sim.udid
        var children: [MenuEntry] = [
            .note("\(sim.runtime) · \(sim.state)"),
            .item(MenuItemModel("Boot", action: .simulator(udid, .boot), enabled: sim.isShutdown)),
            .item(MenuItemModel("Shut Down", action: .simulator(udid, .shutDown), enabled: sim.isBooted)),
            .item(MenuItemModel("Open Simulator", action: .simulator(udid, .open))),
            .item(MenuItemModel("Copy UDID", action: .copyUDID(udid))),
        ]
        if let commands = customCommandsItem(snapshot, .simulator(udid)) { children.append(commands) }
        children += [.separator, .item(MenuItemModel("Erase…", action: .simulator(udid, .erase), enabled: sim.isShutdown))]
        let detail: String? = sim.isBooted ? "▶ Booted" : sim.isShutdown ? nil : sim.state + "…"
        return .item(MenuItemModel(sim.name, detail: detail, indented: indented, children: children))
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
            sharedPortReversesItem(snapshot),
            .item(MenuItemModel("Settings…", action: .openSettings, keyEquivalent: ",")),
            .item(MenuItemModel("Quit Droidbar", action: .quit)),
        ]
    }

    /// "Shared Port Reverses ▸": click a port to remove it, or add one.
    static func sharedPortReversesItem(_ snapshot: Snapshot) -> MenuEntry {
        var children: [MenuEntry] = snapshot.sharedPortReverses.map { port in
            .item(MenuItemModel("tcp:\(port)", detail: "click to remove", action: .removePortReverse(nil, port: port), checked: true))
        }
        if children.isEmpty { children.append(.note("None. Applied to every Device and running emulator")) }
        children.append(.separator)
        children.append(.item(MenuItemModel("Add Shared Port Reverse…", action: .addPortReverse(nil))))
        return .item(MenuItemModel("Shared Port Reverses", children: children))
    }
}
