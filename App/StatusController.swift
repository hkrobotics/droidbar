import AppKit
import KeyboardShortcuts
import DroidbarCore
import os

/// Owns the status item and turns menu actions into `DeviceManager` calls.
final class StatusController {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = StatusPanel()
    private let manager: DeviceManager
    private var registeredApps = Set<String>()
    private var frameTask: Task<Void, Never>?
    private var warned = Set<DeviceID>()
    private var snapshot = Snapshot.empty
    private var observers: SystemObservers?
    private let pairWindow: PairWindowController
    private let settingsWindow: SettingsWindowController
    private var allAppsWindow: AllAppsWindowController!
    private let notifier = Notifier()
    private var dropTarget: StatusDropTarget?
    /// Counts checkmark flashes so only the latest one resets the icon.
    private var flashGeneration = 0
    private var isFlashing = false

    init(configFile: ConfigFile) {
        let manager = DeviceManager(configFile: configFile, environment: AppDelegate.environment)
        self.manager = manager
        pairWindow = PairWindowController { request, id in await manager.pair(request, deviceID: id) }
        settingsWindow = SettingsWindowController(manager: manager)
        allAppsWindow = AllAppsWindowController(manager: manager) { [weak self] id, app in
            self?.openApp(id, package: app.package, name: app.name)
        }
        notifier.onPermissionChange = { [weak self] in
            guard let self else { return }
            apply(snapshot)
        }
        notifier.onMuteApp = { id, package in Task { await manager.muteApp(id, package: package) } }
        notifier.onOpenApp = { [weak self] id, package in self?.openApp(id, package: package, name: nil) }
        notifier.refreshPermission()
        for (name, paused) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            _ = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { await manager.pauseNotifications("sleep", paused: paused) }
            }
        }
        for (name, paused) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            _ = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                Task { await manager.pauseNotifications("lock", paused: paused) }
            }
        }

        StatusIcon.logAssetStatus()
        statusItem.button?.image = StatusIcon.image(connected: false, mirroring: false)
        statusItem.button?.toolTip = "Droidbar"
        Logger.app.info("status item ready: button \(self.statusItem.button != nil), visible \(self.statusItem.isVisible), image \(self.statusItem.button?.image != nil)")
        menu.onOpen = { [weak self] in self?.menuWillOpen() }
        menu.onAction = { [weak self] action in self?.perform(action) }
        statusItem.menu = menu.menu

        let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await snapshot in stream { self?.apply(snapshot) }
        }
        let (events, eventContinuation) = AsyncStream.makeStream(of: ManagerEvent.self)
        Task { [weak self] in
            for await event in events { self?.handle(event) }
        }
        dropTarget = StatusDropTarget { [weak self] paths in self?.install(apks: paths) }
        dropTarget?.attach(to: statusItem.button)
        Task { [manager] in
            await manager.setEventHandler { eventContinuation.yield($0) }
            await manager.setObserver { continuation.yield($0) }
            apply(await manager.snapshot())
            await manager.start()
        }

        Hotkeys.register(quickOpen: { [weak self] in
            guard let self, let device = snapshot.quickOpenDevice else { self?.openMenu(); return }
            allAppsWindow.show(device)
        }, openMenu: { [weak self] in self?.openMenu() },
                         mirrorMostRecent: { [weak self] in self?.mirrorMostRecent() })

        observers = SystemObservers { [weak self] reason in
            Logger.app.info("\(reason, privacy: .public): Auto-connect")
            guard let manager = self?.manager else { return }
            Task { await manager.networkChanged() }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        Logger.app.info("snapshot: \(snapshot.devices.count) devices, connected \(snapshot.anyConnected), mirroring \(snapshot.anyMirroring), \(snapshot.emulators.count) emulators, \(snapshot.simulators.count) simulators")
        var snapshot = snapshot
        snapshot.macNotificationsDenied = notifier.denied
        self.snapshot = snapshot
        updateAppPreferences(snapshot)
        for device in snapshot.devices {
            guard let battery = device.battery else { continue }
            if !battery.low { warned.remove(device.id) }
            else if warned.insert(device.id).inserted {
                notifier.notify(title: "\(device.name) battery low", body: battery.label)
            }
        }
        if !isFlashing { updateIcon() }
        menu.apply(MenuBuilder.build(snapshot))
        dropTarget?.attach(to: statusItem.button)
        settingsWindow.update(tools: snapshot.tools)
        allAppsWindow.update(snapshot)
    }

    private func handle(_ event: ManagerEvent) {
        switch event {
        case let .recordingFinished(path, saved, cleanExit, name):
            if saved {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                if cleanExit {
                    notifier.notify(title: "Recording of \(name) saved", body: (path as NSString).lastPathComponent)
                } else {
                    notifier.notify(title: "Recording \(name) ended with an error", body: "\((path as NSString).lastPathComponent) may be incomplete.")
                }
            } else {
                notifier.notify(title: "Recording \(name) failed", body: "scrcpy did not save \((path as NSString).lastPathComponent). See ~/Library/Logs/Droidbar.")
            }
        case let .mirroringGaveUp(name, detail):
            notifier.notify(title: "Mirroring \(name) stopped", body: detail)
        case let .mirroringFailed(name, detail):
            notifier.notify(title: "Mirroring \(name) could not start", body: detail)
        case let .notification(notification):
            notifier.show(notification)
        case .sessionStarted, .sessionEnded, .appWindowClosed:
            break // The Snapshot shows these.
        }
    }

    private func updateIcon() {
        statusItem.button?.image = StatusIcon.image(connected: snapshot.anyConnected, mirroring: snapshot.anyMirroring)
    }

    /// Opens the status item's menu, as if it had been clicked (the "open menu" hotkey).
    func openMenu() {
        // From the run loop itself, never from inside a main-queue block or a task: the click
        // returns only when the menu closes, and would hold up everything queued behind it.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.statusItem.button?.performClick(nil) }
        }
    }

    func debugPanel(path: [Int]) { menu.debugOpen(path: path) }

    func debugSavePanel(to file: String) {
        guard let (png, page, window) = menu.debugPNG() else { return }
        try? png.write(to: URL(fileURLWithPath: file))
        NSLog("panel %@ page %@ window %@", file, "\(page)", "\(window)")
    }

    func debugSettings() {
        settingsWindow.show(tools: [])
        for delay in [1.0, 2.5, 4.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [settingsWindow] in NSLog("settings %@", settingsWindow.debugClickSidebar()) } }
    }

    /// The "mirror most recently used Device" hotkey: mirror it, or bring its window forward.
    private func mirrorMostRecent() {
        Task { [manager] in
            if let pid = await manager.mirrorMostRecentlyUsed() { bringToFront(pid: pid) }
        }
    }

    /// Shows a checkmark on the icon for a moment: one delayed reset, no repeating timer.
    private func flashSuccess() {
        flashGeneration += 1
        let generation = flashGeneration
        isFlashing = true
        statusItem.button?.image = StatusIcon.success()
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard generation == flashGeneration else { return }
            isFlashing = false
            updateIcon()
        }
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
        case let .rename(id): rename(id)
        case let .forget(id): forget(id)
        case .mirrorAll: Task { await manager.mirrorAll() }
        case .stopAllMirroring: Task { await manager.stopAllMirroring() }
        case .addDeviceByIP: addDeviceByIP()
        case .scanNetwork: Task { await manager.scanNetwork() }
        case .openSettings: settingsWindow.show(tools: snapshot.tools)
        case .quit: NSApp.terminate(nil)
        case let .pair(id): showPair(id)
        case let .startEmulator(name, mode):
            if mode == .wipeData {
                guard confirm("Wipe data of \(name)?", info: "Everything on this emulator is erased and it starts like new.", button: "Wipe Data")
                else { return }
            }
            Task { await manager.startEmulator(name, mode: mode) }
        case let .stopEmulator(name): Task { await manager.stopEmulator(name) }
        case let .simulator(udid, action):
            if action == .erase {
                let name = snapshot.simulators.first { $0.udid == udid }?.name ?? "this simulator"
                guard confirm("Erase \(name)?", info: "All of its content and settings are deleted.", button: "Erase") else { return }
            }
            Task { await manager.simulatorAction(udid, action) }
        case let .copyUDID(udid):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(udid, forType: .string)
        case let .addPortReverse(id): addPortReverse(id)
        case let .removePortReverse(id, port): Task { await manager.removePortReverse(port, from: id) }
        case let .runCustomCommand(index, subject):
            Task {
                guard let outcome = await manager.runCustomCommand(index: index, subject: subject) else { return }
                if outcome.succeeded {
                    flashSuccess()
                } else {
                    notifier.notify(title: "\(outcome.name) failed", body: outcome.detail)
                }
            }
        case let .screenshot(target): screenshot(target)
        case let .record(target): Task { await manager.record(target) }
        case let .stopRecording(target): Task { await manager.stop(target) }
        case let .mirrorEmulator(name): Task { await manager.mirrorEmulator(name) }
        case let .stopEmulatorMirroring(name): Task { await manager.stop(.emulator(name)) }
        case let .openApp(id, package): openApp(id, package: package, name: nil)
        case let .showAllApps(id):
            guard let device = snapshot.devices.first(where: { $0.id == id }) else { return }
            allAppsWindow.show(device)
        case let .focusAppWindow(pid): bringToFront(pid: pid)
        case let .send(id, kind):
            let value: String?
            if kind == "file" {
                let panel = NSOpenPanel()
                guard panel.runModal() == .OK else { return }
                value = panel.url?.path
            } else { value = NSPasteboard.general.string(forType: .string) }
            Task {
                guard let value, await manager.send(id, kind: kind, value: value) else {
                    notifier.notify(title: "Send to Device failed", body: "Check the connection and input. For text, focus an editable field that allows typing or pasting.")
                    return
                }
                // What was sent is never shown: it came from the clipboard.
                let name = deviceName(id)
                switch kind {
                case "link": notifier.notify(title: "Link opened on \(name)", body: "From this Mac's clipboard.")
                case "text": notifier.notify(title: "Text typed on \(name)", body: "From this Mac's clipboard.")
                default: notifier.notify(title: "File sent to \(name)", body: ((value as NSString).lastPathComponent) + " is in its Download folder.")
                }
            }
        case let .grab(id, kind):
            Task {
                guard let data = await manager.grab(id, kind: kind), let image = NSImage(data: data) else {
                    notifier.notify(title: "Grab from Device failed", body: "No readable image found.")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
                notifier.notify(title: kind == "photo" ? "Latest photo copied" : "Latest screenshot copied",
                                body: "From \(deviceName(id)), on this Mac's clipboard.")
            }
        case let .developer(id, kind):
            if ["log", "clear", "uninstall"].contains(kind) {
                guard let device = snapshot.devices.first(where: { $0.id == id }) else { return }
                let label = kind == "log" ? "Live App Log" : kind == "clear" ? "Clear App Data" : "Uninstall App"
                allAppsWindow.pick(device, title: label, choose: { [weak self] app in
                    guard let self else { return }
                    guard kind == "log" || self.confirm(label + "?", info: "This removes data for \(app.name) on \(device.name).", button: label) else { return }
                    self.runDeveloper(id, kind: kind, value: app.package)
                })
            } else if kind == "link" {
                if let input = prompt(title: "Developer Tools", message: "Deep link", placeholder: "", initial: "", button: "Continue") {
                    runDeveloper(id, kind: kind, value: input)
                }
            } else { runDeveloper(id, kind: kind, value: "") }
        case let .background(id):
            guard let input = prompt(title: "Record in Background", message: "Time limit in seconds. Leave blank to record until stopped.", placeholder: "Unlimited", initial: "", button: "Record") else { return }
            let limit = Int(input)
            guard input.isEmpty || (limit ?? 0) > 0 else { NSSound.beep(); return }
            Task { await manager.recordBackground(id, seconds: limit) }
        case let .control(id, control):
            Task {
                if await !manager.control(id, control) { notifier.notify(title: control.details.0, body: "Device command failed") }
            }
        case let .cameraZoom(id, zoom): Task { await manager.setCameraZoom(id, zoom: zoom) }
        case let .media(id, mode):
            Task {
                guard await manager.startMedia(id, mode: mode), mode == .webcam else { return }
                let helper = NSAlert()
                helper.messageText = "Use as Webcam"
                helper.informativeText = """
                1. In OBS, add a macOS Screen Capture source and choose Window Capture.
                2. Select the Device’s Camera window and fit it to the canvas.
                3. Click Start Virtual Camera in OBS.
                4. Choose OBS Virtual Camera in your video app.

                Leave the Camera window open. Stop Virtual Camera in OBS when finished, then choose Stop Mirroring.
                """
                NSApp.activate()
                helper.runModal()
            }
        case let .everyday30(id): Task { await manager.toggleEveryday30(id) }
        case let .mute(id):
            guard let device = snapshot.devices.first(where: { $0.id == id }) else { return }
            allAppsWindow.pick(device, title: "Mute Notifications from Apps", muted: device.mutedPackages, save: { [manager] names in
                Task { await manager.mute(id, packages: names.joined(separator: ",")) }
            })
        case let .toggleNotifications(id):
            // Ask for permission when it is switched on, so the prompt explains itself.
            if snapshot.devices.first(where: { $0.id == id })?.notifications == false { notifier.requestPermission() }
            Task { await manager.toggleNotifications(id) }
        case let .useKeyboardAndMouse(id): Task { await manager.useKeyboardAndMouse(id) }
        case let .stopKeyboardAndMouse(id): Task { await manager.stopKeyboardAndMouse(id) }
        }
    }

    // MARK: Stage 5 actions

    private func runDeveloper(_ id: DeviceID, kind: String, value: String) {
        Task {
            if kind == "log", let stream = await manager.appLog(id, package: value) {
                showLog(stream, title: value)
                return
            }
            let succeeded = kind == "log" ? false : await manager.developer(id, kind: kind, value: value)
            guard succeeded else {
                notifier.notify(title: "Developer command failed", body: kind == "clean" ? "Allow demo mode in Developer options first." : "Check the Device and app.")
                return
            }
            let name = deviceName(id)
            switch kind {
            case "link": notifier.notify(title: "Deep link opened on \(name)", body: value)
            case "dark": notifier.notify(title: "Dark mode toggled on \(name)", body: "")
            case "clean": notifier.notify(title: "Status bar cleaned on \(name)", body: "Restore Status Bar puts it back.")
            case "restore": notifier.notify(title: "Status bar restored on \(name)", body: "")
            case "clear": notifier.notify(title: "App data cleared on \(name)", body: value)
            case "uninstall": notifier.notify(title: "App uninstalled from \(name)", body: value)
            default: break
            }
        }
    }

    /// Opens an app (nil: a Desktop) in an App Window and brings it forward once scrcpy has a window.
    private func openApp(_ id: DeviceID, package: String?, name: String?) {
        Task { [manager] in
            guard let pid = await manager.openApp(id, package: package, name: name) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            bringToFront(pid: pid)
        }
    }

    private func deviceName(_ id: DeviceID) -> String {
        snapshot.devices.first { $0.id == id }?.name ?? "the Device"
    }

    // MARK: Stage 3 actions

    private func screenshot(_ target: AndroidTarget) {
        Task { [manager] in
            switch await manager.screenshot(target) {
            case let .success(png):
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setData(png, forType: .png)
                flashSuccess()
                notifier.notify(title: "Screenshot copied", body: "On this Mac's clipboard. Paste it anywhere.")
            case let .failure(error):
                notifier.notify(title: "Screenshot failed", body: error.description)
            }
        }
    }

    /// APKs dropped on the icon: install on the only Connected Device or running emulator, ask
    /// when there are several, say so when there are none.
    private func install(apks: [String]) {
        switch ApkInstall.choose(in: snapshot) {
        case .none:
            notifier.notify(title: "Nowhere to install", body: "Connect a Device or start an emulator, then drop the APK again.")
        case let .one(target):
            install(apks: apks, on: target)
        case let .choose(targets):
            chooseInstallTarget(targets, apks: apks)
        }
    }

    private func chooseInstallTarget(_ targets: [InstallTarget], apks: [String]) {
        guard let button = statusItem.button else { return }
        let picker = NSMenu(title: "Install on")
        let names = apks.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        let header = NSMenuItem(title: "Install \(names) on", action: nil, keyEquivalent: "")
        header.isEnabled = false
        picker.addItem(header)
        for target in targets {
            picker.addItem(MenuClosure.item(target.name) { [weak self] in self?.install(apks: apks, on: target) })
        }
        picker.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func install(apks: [String], on target: InstallTarget) {
        Task { [manager] in
            for apk in apks {
                let outcome = await manager.installAPK(at: apk, on: target)
                if outcome.succeeded {
                    flashSuccess()
                    notifier.notify(title: "Installed on \(outcome.targetName)", body: outcome.apkName)
                } else {
                    notifier.notify(title: "Installing \(outcome.apkName) on \(outcome.targetName) failed", body: outcome.detail)
                }
            }
        }
    }

    private func showPair(_ id: DeviceID) {
        let device = snapshot.devices.first { $0.id == id }
        // The address may carry a port; the pairing port is a different one.
        let ip = device?.address.map { AdbParser.splitAddress($0)?.0 ?? $0 }
        pairWindow.show(deviceID: id, name: device?.name ?? "", ip: ip)
    }

    private func addPortReverse(_ id: DeviceID?) {
        let name = id.flatMap { id in snapshot.devices.first { $0.id == id }?.name }
        let message = name.map { "A port on \($0) that should reach the same port on this Mac." }
            ?? "A port reversed on every Device and running emulator, reaching the same port on this Mac."
        guard let text = prompt(title: id == nil ? "Add Shared Port Reverse" : "Add Port Reverse", message: message,
                                placeholder: "8081", initial: "", button: "Add")
        else { return }
        guard let port = PortReverses.parsePort(text) else {
            alert("“\(text)” is not a port number.")
            return
        }
        Task { [manager] in await manager.addPortReverse(port, to: id) }
    }

    private func confirm(_ title: String, info: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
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
        // Pre-fill this Mac's own network prefix so only the last number needs typing.
        let prefix = LocalNetwork.primaryIPv4()
            .map { $0.split(separator: ".").dropLast().joined(separator: ".") + "." } ?? ""
        guard let text = prompt(title: "Add Device by IP",
                                message: prefix.isEmpty ? "The Device's IP address on this network."
                                                        : "Type the last number of the Device's IP address.",
                                placeholder: "IP address", initial: prefix, button: "Add", caretAtEnd: true)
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

    // MARK: Dialogs

    private func prompt(title: String, message: String, placeholder: String, initial: String, button: String,
                        caretAtEnd: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        let field = caretAtEnd ? CaretAtEndTextField(frame: frame) : NSTextField(frame: frame)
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

/// Runs a closure when a menu item is chosen; kept alive as the item's represented object
/// (an item's target is weak). For small one-off menus.
final class MenuClosure: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    static func item(_ title: String, _ handler: @escaping () -> Void) -> NSMenuItem {
        let closure = MenuClosure(handler)
        let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        item.target = closure
        item.representedObject = closure
        return item
    }

    @objc func run() { handler() }
}

/// A text field that puts the caret after its text when focused, instead of selecting all of it,
/// so a pre-filled prefix is extended by typing and not replaced.
private final class CaretAtEndTextField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, let editor = currentEditor() {
            editor.selectedRange = NSRange(location: stringValue.utf16.count, length: 0)
        }
        return became
    }
}

extension StatusController {
    private func updateAppPreferences(_ snapshot: Snapshot) {
        var current = Set<String>()
        for device in snapshot.devices {
            for app in device.pinnedApps {
                let key = AppWindow.preferenceKey(device.id, app.package)
                current.insert(key)
                if !registeredApps.contains(key) {
                    KeyboardShortcuts.onKeyUp(for: .init(key)) { [weak self] in
                        self?.openApp(device.id, package: app.package, name: app.name)
                    }
                }
            }
        }
        for key in registeredApps.subtracting(current) { KeyboardShortcuts.removeHandler(for: .init(key)) }
        registeredApps = current
        if snapshot.appWindows.isEmpty {
            frameTask?.cancel()
            frameTask = nil
        } else if frameTask == nil {
            frameTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.saveFrames()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func saveFrames() {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return }
        for row in snapshot.appWindows {
            guard let package = row.package,
                  let window = windows.first(where: { $0[kCGWindowOwnerPID as String] as? Int32 == row.pid && $0[kCGWindowLayer as String] as? Int == 0 }),
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  let screen = NSScreen.screens.first(where: { screen in
                      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return false }
                      return CGDisplayBounds(number).contains(CGPoint(x: x + w / 2, y: y + h / 2))
                  }) else { continue }
            let content = NSWindow.contentRect(forFrameRect: CGRect(x: x, y: y, width: w, height: h), styleMask: [.titled, .resizable])
            let frame = [Int(x), Int(y), Int(content.width * screen.backingScaleFactor), Int(content.height * screen.backingScaleFactor)]
            let key = AppWindow.preferenceKey(row.deviceID, package)
            if UserDefaults.standard.array(forKey: key) as? [Int] != frame { UserDefaults.standard.set(frame, forKey: key) }
        }
    }
}

extension StatusController {
    private func showLog(_ stream: LineStream, title: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 360),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 620, height: 360))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        scroll.documentView = text
        window.contentView = scroll
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let reader = Task {
            for await line in stream.lines {
                text.textStorage?.append(NSAttributedString(string: line + "\n"))
                if let storage = text.textStorage, storage.length > 100000 {
                    storage.deleteCharacters(in: NSRange(location: 0, length: 50000))
                }
                text.scrollToEndOfDocument(nil)
            }
        }
        Task {
            while window.isVisible { try? await Task.sleep(for: .milliseconds(250)) }
            reader.cancel()
            stream.stop()
        }
    }
}
