import AppKit
import DroidbarCore
import os

/// Owns the status item and turns menu actions into `DeviceManager` calls.
final class StatusController {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = StatusMenu()
    private let manager: DeviceManager
    private var snapshot = Snapshot.empty
    private var observers: SystemObservers?

    init(configFile: ConfigFile) {
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/Droidbar")
        manager = DeviceManager(configFile: configFile, environment: .init(logDirectory: logs))

        statusItem.menu = menu
        statusItem.button?.image = StatusIcon.image(connected: false, mirroring: false)
        statusItem.button?.toolTip = "Droidbar"
        Logger.app.info("status item ready: button \(self.statusItem.button != nil), visible \(self.statusItem.isVisible), image \(self.statusItem.button?.image != nil)")
        menu.onOpen = { [weak self] in self?.menuWillOpen() }
        menu.onAction = { [weak self] action in self?.perform(action) }

        let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await snapshot in stream { self?.apply(snapshot) }
        }
        Task { [manager] in
            await manager.setObserver { continuation.yield($0) }
            apply(await manager.snapshot())
            await manager.start()
        }

        observers = SystemObservers { [weak self] reason in
            Logger.app.info("\(reason, privacy: .public): Auto-connect")
            guard let manager = self?.manager else { return }
            Task { await manager.networkChanged() }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        Logger.app.info("snapshot: \(snapshot.devices.count) devices, connected \(snapshot.anyConnected), mirroring \(snapshot.anyMirroring)")
        self.snapshot = snapshot
        statusItem.button?.image = StatusIcon.image(connected: snapshot.anyConnected, mirroring: snapshot.anyMirroring)
        menu.apply(MenuBuilder.build(snapshot))
    }

    private func menuWillOpen() {
        Task { [manager] in await manager.menuOpened() }
    }

    // MARK: Actions

    private func perform(_ action: MenuAction) {
        let manager = manager
        switch action {
        case let .primary(id):
            Task {
                if let pid = await manager.primaryAction(id) { bringToFront(pid: pid) }
            }
        case let .connect(id): Task { await manager.connect(id) }
        case let .disconnect(id): Task { await manager.disconnect(id) }
        case let .mirror(id, profile): Task { await manager.mirror(id, profile: profile) }
        case let .stopMirroring(id): Task { await manager.stopMirroring(id) }
        case let .setDefaultProfile(id, profile): Task { await manager.setDefaultProfile(id, profile) }
        case let .setMaxSize(id, size): Task { await manager.setMaxSize(id, size) }
        case let .toggleAudio(id): Task { await manager.toggleAudio(id) }
        case let .toggleAlwaysOnTop(id): Task { await manager.toggleAlwaysOnTop(id) }
        case let .toggleScreenOff(id): Task { await manager.toggleScreenOff(id) }
        case let .toggleStayAwake(id): Task { await manager.toggleStayAwake(id) }
        case let .togglePinnedPort(id): Task { await manager.togglePinnedPort(id) }
        case let .toggleAutoConnect(id): Task { await manager.toggleAutoConnect(id) }
        case let .setKind(id, kind): Task { await manager.setKind(id, kind) }
        case let .rename(id): rename(id)
        case let .forget(id): forget(id)
        case .mirrorAll: Task { await manager.mirrorAll() }
        case .stopAllMirroring: Task { await manager.stopAllMirroring() }
        case .addDeviceByIP: addDeviceByIP()
        case .scanNetwork: Task { await manager.scanNetwork() }
        case .openConfigFile: openConfigFile()
        case .quit: NSApp.terminate(nil)
        }
    }

    /// Brings a scrcpy window to the front. scrcpy is not a bundled app, so this may not work for
    /// every build of it; it is harmless when it does not.
    private func bringToFront(pid: Int32) {
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            Logger.app.notice("no running application for scrcpy \(pid)")
            return
        }
        app.activate(options: [.activateAllWindows])
    }

    private func addDeviceByIP() {
        guard let text = prompt(title: "Add Device by IP", message: "The Device's IP address on this network.",
                                placeholder: "192.168.1.20", initial: "", button: "Add")
        else { return }
        // Accept "ip" or "ip:port"; the port is found by connecting anyway.
        let ip = text.split(separator: ":").first.map(String.init) ?? text
        guard AdbParser.isIPv4(ip) else {
            alert("“\(text)” is not an IPv4 address.")
            return
        }
        Task { [manager] in await manager.addDevice(ip: ip) }
    }

    private func rename(_ id: DeviceID) {
        let current = snapshot.devices.first { $0.id == id }?.name ?? ""
        guard let name = prompt(title: "Rename \(current)", message: "Leave empty to use the model name.",
                                placeholder: "Nickname", initial: current, button: "Rename")
        else { return }
        Task { [manager] in await manager.rename(id, to: name) }
    }

    private func forget(_ id: DeviceID) {
        let name = snapshot.devices.first { $0.id == id }?.name ?? "this Device"
        let alert = NSAlert()
        alert.messageText = "Forget \(name)?"
        alert.informativeText = "Droidbar removes it and everything remembered about it. The Device may still trust this Mac."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { [manager] in await manager.forget(id) }
    }

    private func openConfigFile() {
        let url = URL(fileURLWithPath: snapshot.configPath)
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: Dialogs

    private func prompt(title: String, message: String, placeholder: String, initial: String, button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func alert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        NSApp.activate()
        alert.runModal()
    }
}
