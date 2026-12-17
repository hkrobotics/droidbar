import DroidbarCore
import Foundation

/// `--run-action <action> <argument…>`: runs one action through the same `DeviceManager` code the
/// menu uses, waits for it, and exits. For checking work from the command line; it changes
/// things, so use it with a temporary `--config`.
enum RunAction {
    static let usage = """
    usage: Droidbar --run-action <action> [--config <path>]
      camera-zoom <id> 1|2|5
      battery <id> | connect <id> | quick-open <query> | everyday-30 <id>
      mute <id> <packages> | notification-pause <id> | audio-handover <id>
      control <id> play|louder|quieter|lock|priority|off
      send <id> link|text|file <value> | grab <id> photo|screenshot <path>
      developer <id> link|dark|clean|restore|log|clear|uninstall [value] [--confirm]
      profile-frame <name> <crop|none> <0|90|180|270|auto>
      boot-simulator <udid> | shutdown-simulator <udid>
      start-emulator <avd> | stop-emulator <avd>
      run-command <index> device|emulator|simulator <id>
      screenshot device|emulator <id> <output.png>
      record device|emulator <id> <seconds> [--background]
      mirror device|emulator <id> <seconds> [--profile <name>] [--mode listen|output|mic|front|back|torch|zoom|cameraRecord|webcam]
      install-apk <path.apk> [<adb serial>]
      list-apps <device id> [--names]
      open-app <device id> <package>|desktop [<seconds>]
      watch-notifications <device id> <seconds> [--show <package>]
      render-settings <out.png> [--page general|profiles|portReverses|commands|tools] [--profile <name>] [--light]
      render-panel <out.png> [--path <row>,<row>…] [--snapshot <dump-state.json>] [--light]
    """

    static func run(arguments: [String]) async -> Int32 {
        guard let index = arguments.firstIndex(of: "--run-action") else { return fail(usage) }
        let rest = Array(arguments[(index + 1)...].prefix { $0 != "--config" })
        guard rest.count >= 2 else { return fail(usage) }
        let manager = DeviceManager(configFile: AppDelegate.configFile(arguments: arguments),
                                    environment: AppDelegate.environment)
        let (events, continuation) = AsyncStream.makeStream(of: Item.self)
        await manager.setEventHandler { continuation.yield(.event($0)) }
        async let devices: Void = manager.refresh()
        async let virtual: Void = manager.refreshVirtualDevices()
        _ = await (devices, virtual)

        let target = rest[1]
        func option(_ name: String) -> String? {
            rest.firstIndex(of: name).flatMap { $0 + 1 < rest.count ? rest[$0 + 1] : nil }
        }
        switch rest[0] {
        case "render-settings":
            // render-settings <out.png> [--page general|profiles|portReverses|commands|tools] [--profile <name>] [--light]
            let controller = SettingsWindowController(manager: manager)
            let page = option("--page").flatMap(SettingsPage.init(rawValue:)) ?? .general
            guard let png = await controller.renderPNG(page: page, editProfile: option("--profile"), tools: await manager.snapshot().tools,
                                                       dark: !rest.contains("--light")),
                  (try? png.write(to: URL(fileURLWithPath: target))) != nil else { return fail("Could not render Settings") }
            return 0
        case "render-panel":
            // render-panel <out.png> [--path 1,0] [--snapshot <dump-state.json>] [--light]
            var snapshot = await manager.snapshot()
            if let file = option("--snapshot") {
                do {
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    snapshot = try decoder.decode(Snapshot.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
                } catch {
                    return fail("Could not read \(file): \(error)")
                }
            }
            let path = (option("--path") ?? "").split(separator: ",").compactMap { Int($0) }
            guard let png = StatusPanel.renderPNG(entries: MenuBuilder.build(snapshot), path: path, dark: !rest.contains("--light")),
                  (try? png.write(to: URL(fileURLWithPath: target))) != nil else { return fail("Could not render the panel") }
            return 0
        case "camera-zoom":
            guard rest.count == 3, let value = Int(rest[2]), let zoom = CameraZoom(rawValue: value) else { return fail(usage) }
            await manager.setCameraZoom(target, zoom: zoom)
        case "battery":
            guard let battery = await manager.snapshot().devices.first(where: { $0.id == target })?.battery else { return fail("Battery unavailable") }
            print(battery.label)
            return 0
        case "connect": await manager.connect(target)
        case "mute":
            guard rest.count == 3 else { return fail(usage) }
            await manager.mute(target, packages: rest[2])
        case "notification-pause":
            await manager.pauseNotifications("lock", paused: true)
            print(await manager.notificationStreamDevices().contains(target) ? "running" : "paused")
            await manager.pauseNotifications("lock", paused: false)
        case "everyday-30": await manager.toggleEveryday30(target)
        case "audio-handover":
            guard await manager.snapshot().devices.first(where: { $0.id == target })?.effective.audio == true else {
                return fail("Enable Audio in the test config")
            }
            await manager.mirror(target, profile: nil)
            try? await Task.sleep(for: .seconds(3))
            let owner = await manager.audioOwner(target)
            let desktop = await manager.openApp(target, package: nil)
            try? await Task.sleep(for: .seconds(3))
            await manager.stop(.device(target))
            try? await Task.sleep(for: .seconds(4))
            let next = await manager.audioOwner(target)
            let windows = await manager.appWindowPIDs(target)
            await manager.stopAllMirroring()
            for _ in 0..<60 {
                let state = await manager.snapshot()
                if state.appWindows.isEmpty, await manager.audioOwner(target) == nil, await !manager.hasSession(.device(target)) { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let desktop, windows.contains(desktop), owner != nil, next != nil, owner != next,
                  await manager.audioOwner(target) == nil else { return fail("Audio hand-over failed") }
            print("Audio transferred and stopped")
        case "control":
            guard rest.count == 3, let control = PhoneControl(rawValue: rest[2]), await manager.control(target, control) else { return fail("Control failed") }
        case "send":
            guard rest.count == 4, await manager.send(target, kind: rest[2], value: rest[3]) else { return fail("Send failed") }
        case "grab":
            guard rest.count == 4, let data = await manager.grab(target, kind: rest[2]) else { return fail("No image") }
            do { try data.write(to: URL(fileURLWithPath: rest[3]), options: .withoutOverwriting) }
            catch { return fail(error.localizedDescription) }
        case "developer":
            guard rest.count >= 3 else { return fail(usage) }
            let kind = rest[2]
            let value = rest.count > 3 ? rest[3] : ""
            if ["clear", "uninstall"].contains(kind), !rest.contains("--confirm") { return fail("Requires --confirm") }
            if kind == "log" {
                guard let stream = await manager.appLog(target, package: value) else { return fail("App unavailable") }
                Task { try? await Task.sleep(for: .seconds(10)); stream.stop() }
                var count = 0
                for await _ in stream.lines { count += 1 }
                print(count)
            } else if await !manager.developer(target, kind: kind, value: value) { return fail("Developer command failed") }
        case "profile-frame":
            guard rest.count == 4 else { return fail(usage) }
            let crop = rest[2] == "none" ? "" : rest[2]
            let rotation = rest[3] == "auto" ? "" : "@" + rest[3]
            do {
                _ = try await manager.editConfig { config in
                    var controls = ProfileControls(options: config.profile(named: target)?.options ?? [])
                    controls.crop = crop
                    controls.orientation = rotation
                    guard controls.validFrame else { throw CocoaError(.fileReadCorruptFile) }
                    try config.setProfileOptions(target, controls.options)
                }
            } catch { return fail(error.localizedDescription) }
        case "boot-simulator": await manager.simulatorAction(target, .boot)
        case "shutdown-simulator": await manager.simulatorAction(target, .shutDown)
        case "start-emulator": await manager.startEmulator(target)
        case "stop-emulator": await manager.stopEmulator(target)
        case "run-command":
            guard rest.count >= 4, let commandIndex = Int(target) else { return fail(usage) }
            let subject: CommandSubject
            switch rest[2] {
            case "device": subject = .device(rest[3])
            case "emulator": subject = .emulator(rest[3])
            case "simulator": subject = .simulator(rest[3])
            default: return fail(usage)
            }
            guard let outcome = await manager.runCustomCommand(index: commandIndex, subject: subject) else {
                return fail("no Custom Command \(commandIndex) for \(rest[2])")
            }
            print(outcome.succeeded ? "\(outcome.name): succeeded" : "\(outcome.name) failed: \(outcome.detail)")
            return outcome.succeeded ? 0 : 1
        case "screenshot":
            guard rest.count >= 4, let android = androidTarget(rest[1], rest[2]) else { return fail(usage) }
            switch await manager.screenshot(android) {
            case let .success(png):
                do {
                    try png.write(to: URL(fileURLWithPath: rest[3]))
                } catch {
                    return fail("could not write \(rest[3]): \(error.localizedDescription)")
                }
                print("screenshot: \(png.count) bytes of PNG")
            case let .failure(error):
                return fail(error.description)
            }
        case "record":
            guard rest.count >= 4, let android = androidTarget(rest[1], rest[2]), let seconds = Double(rest[3]) else { return fail(usage) }
            if rest.contains("--background") {
                guard case let .device(id) = android, let limit = Int(rest[3]), limit > 0 else { return fail(usage) }
                await manager.recordBackground(id, seconds: limit)
            } else { await manager.record(android) }
            guard let path = await manager.recordingPath(android) else {
                return fail(await manager.snapshot().message ?? "recording did not start")
            }
            print("recording to \(path)")
            try? await Task.sleep(for: .seconds(seconds + (rest.contains("--background") ? 2 : 0)))
            // The same Stop Recording the menu uses: SIGTERM, then wait for scrcpy to finish the file.
            await manager.stop(android)
            for await item in events {
                guard case let .event(event) = item else { continue }
                print(describe(event))
                if case let .recordingFinished(finished, saved, cleanExit, _) = event, finished == path {
                    return saved && cleanExit ? 0 : fail("recording not saved cleanly: \(path)")
                }
            }
        case "mirror":
            // Mirrors for <seconds>, printing each session start and end, including automatic
            // restarts; then stops whatever is running. For checking the restart rule.
            guard rest.count >= 4, let android = androidTarget(rest[1], rest[2]), let seconds = Double(rest[3]) else { return fail(usage) }
            let profile = option("--profile")
            switch android {
            case let .device(id):
                if let value = option("--mode") {
                    guard let mode = MediaMode(rawValue: value), await manager.startMedia(id, mode: mode) else { return fail("Cannot start media") }
                } else { await manager.mirror(id, profile: profile) }
            case let .emulator(avd): await manager.mirrorEmulator(avd, profile: profile)
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                let running = await manager.hasSession(android)
                await manager.stop(android)
                continuation.yield(.stopRequested(running: running))
                // scrcpy 5.1 takes several seconds to exit after SIGTERM; give up waiting after 30.
                try? await Task.sleep(for: .seconds(30))
                continuation.yield(.timedOut)
            }
            var stopping = false
            loop: for await item in events {
                switch item {
                case let .event(event):
                    print(describe(event))
                    if stopping, case .sessionEnded = event { break loop }
                    // Ended for good on its own (failed to start, gave up, or a clean exit).
                    if case let .sessionEnded(_, _, _, decision) = event, decision == .stay || decision == .failedToStart
                        || decision == .giveUp { break loop }
                case let .stopRequested(running):
                    print("stop requested (session running: \(running))")
                    stopping = true
                    if !running { break loop }
                case .timedOut:
                    return fail("scrcpy did not exit within 30 s of Stop")
                }
            }
            if let message = await manager.snapshot().message { print("message: \(message)") }
            return 0
        case "install-apk":
            let snapshot = await manager.snapshot()
            let chosen: InstallTarget
            if rest.count >= 3 {
                guard let match = ApkInstall.targets(in: snapshot).first(where: { $0.adbSerial == rest[2] }) else {
                    return fail("\(rest[2]) is not a Connected Device or running emulator")
                }
                chosen = match
            } else {
                switch ApkInstall.choose(in: snapshot) {
                case .none: return fail("no Connected Device or running emulator")
                case let .one(only): chosen = only
                case let .choose(all): return fail("several targets; pass one of: " + all.map(\.adbSerial).joined(separator: ", "))
                }
            }
            let outcome = await manager.installAPK(at: target, on: chosen)
            print(outcome.succeeded ? "installed \(outcome.apkName) on \(outcome.targetName)" : "failed: \(outcome.detail)")
            return outcome.succeeded ? 0 : 1
        case "list-apps":
            // Prints only counts unless --names is given: an app list says a lot about its owner.
            switch await manager.listApps(target, refresh: true) {
            case let .success(apps):
                let user = apps.filter { !$0.isSystem }.count
                print("\(apps.count) apps (\(user) user, \(apps.count - user) system)")
                if rest.contains("--names") {
                    for app in apps { print("\(app.isSystem ? "*" : "-") \(app.name)  \(app.package)") }
                }
                return 0
            case let .failure(error):
                return fail(error.description)
            }
        case "open-app", "quick-open":
            var target = target
            var rest = rest
            if rest[0] == "quick-open" {
                guard let device = await manager.snapshot().quickOpenDevice,
                      case let .success(apps) = await manager.listApps(device.id, refresh: true),
                      let app = AppListParser.filter(apps, query: target, showSystem: false).first else {
                    return fail("No matching app on a Connected Device")
                }
                target = device.id
                rest = ["open-app", target, app.package]
            }
            // Opens an App Window through the menu's code, keeps it open for <seconds>, then
            // closes it like Stop and waits for scrcpy to exit.
            guard rest.count >= 3 else { return fail(usage) }
            let package = rest[2] == "desktop" ? nil : rest[2]
            let seconds = rest.count >= 4 ? Double(rest[3]) ?? 4 : 4
            guard let pid = await manager.openApp(target, package: package) else {
                return fail(await manager.snapshot().message ?? "the App Window did not open")
            }
            let title = await manager.snapshot().appWindows.first { $0.pid == pid }?.title ?? "?"
            print("App Window \(pid) opened: \(title)")
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                let open = await manager.appWindowPIDs(target).contains(pid)
                print("after \(seconds) s: \(open ? "still open" : "already closed"); closing")
                await manager.closeAppWindow(pid)
                try? await Task.sleep(for: .seconds(30))
                continuation.yield(.timedOut)
            }
            for await item in events {
                switch item {
                case let .event(.appWindowClosed(_, closed, status)) where closed == pid:
                    print("App Window \(pid) exited with \(status.map(String.init) ?? "unknown")")
                    if let message = await manager.snapshot().message { print("message: \(message)") }
                    return status == 0 ? 0 : 1
                case .timedOut:
                    return fail("scrcpy did not exit within 30 s of closing")
                default:
                    continue
                }
            }
        case "watch-notifications":
            // Turns Notification Mirroring on for the Device (in the config given), reads the
            // stream for <seconds>, and reports what it would show. Only code availability is printed for
            // the package named with --show, so a check never prints anyone's messages.
            guard rest.count >= 3, let seconds = Double(rest[2]) else { return fail(usage) }
            let show = option("--show")
            if target.hasPrefix("emulator:") {
                _ = await manager.watchNotifications(target)
            } else if await manager.snapshot().devices.first(where: { $0.id == target })?.notifications != true {
                await manager.toggleNotifications(target)
            }
            guard await manager.notificationStreamDevices().contains(target) else {
                return fail("no notification stream for \(target) (not connected?)")
            }
            print("watching notifications for \(seconds) s")
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                continuation.yield(.timedOut)
            }
            var others = 0
            var mine = 0
            loop: for await item in events {
                switch item {
                case let .event(.notification(n)):
                    if let show, n.package == show {
                        mine += 1
                        print(oneTimeCode((n.title ?? "") + " " + (n.text ?? "")) == nil ? "no code" : "Copy code available")
                    } else {
                        others += 1
                    }
                case .timedOut:
                    break loop
                default:
                    continue
                }
            }
            await manager.stopAllNotificationStreams()
            print("\(mine) matching, \(others) other notification\(others == 1 ? "" : "s") (contents not shown)")
            return 0
        default:
            return fail(usage)
        }
        if let message = await manager.snapshot().message { return fail(message) }
        print("done")
        return 0
    }

    /// What the action waits on: the manager's events, and its own markers.
    private enum Item: Sendable {
        case event(ManagerEvent)
        case stopRequested(running: Bool)
        case timedOut
    }

    private static func androidTarget(_ kind: String, _ id: String) -> AndroidTarget? {
        switch kind {
        case "device": .device(id)
        case "emulator": .emulator(id)
        default: nil
        }
    }

    private static func describe(_ event: ManagerEvent) -> String {
        let stamp = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
        return switch event {
        case let .sessionStarted(name, pid, attempt):
            "\(stamp) started scrcpy \(pid) for \(name)" + (attempt > 0 ? " (restart \(attempt))" : "")
        case let .sessionEnded(name, pid, status, decision):
            "\(stamp) scrcpy \(pid) for \(name) exited with \(status.map(String.init) ?? "unknown"): \(decision)"
        case let .recordingFinished(path, saved, cleanExit, _):
            "\(stamp) recording finished: \(path) (saved: \(saved), clean exit: \(cleanExit))"
        case let .mirroringGaveUp(name, detail):
            "\(stamp) gave up on \(name): \(detail)"
        case let .mirroringFailed(name, detail):
            "\(stamp) \(name) could not start: \(detail)"
        case .notification:
            "\(stamp) notification (contents not shown)"
        case let .appWindowClosed(title, pid, status):
            "\(stamp) App Window \(pid) (\(title)) exited with \(status.map(String.init) ?? "unknown")"
        }
    }

    private static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        return 1
    }
}
