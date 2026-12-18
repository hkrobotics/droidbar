import Foundation

/// An App Window droidbar opened: one scrcpy process on its own virtual screen.
struct AppWindowSession: Equatable {
    var pid: Int32
    var deviceID: DeviceID
    var package: String?
    var title: String
    /// It plays the Device's sound on the Mac.
    var audio = false
    var wantsAudio = false
    var openedAt: ContinuousClock.Instant = .now
    var closeRequested = false

    var row: AppWindowRow {
        AppWindowRow(pid: pid, deviceID: deviceID, package: package, title: title, isClosing: closeRequested)
    }
}

/// A `scrcpy --otg` process.
struct OtgSession: Equatable {
    var pid: Int32
    var stopRequested = false
}

/// Why the app list could not be read.
public enum AppListError: Error, Sendable, Equatable, CustomStringConvertible {
    case notConnected(String)
    case noTools
    case failed(String)

    public var description: String {
        switch self {
        case let .notConnected(name): "\(name) is not connected"
        case .noTools: "Listing apps needs adb and scrcpy"
        case let .failed(detail): detail
        }
    }
}

// MARK: Apps and App Windows (stage 5)

extension DeviceManager {
    /// The target behind an id: a Device, or a running emulator written `emulator:<avd>`. App
    /// Windows and the app list work for both; only Devices remember pinned and recent apps.
    func appTarget(_ id: DeviceID) -> AndroidTarget {
        id.hasPrefix("emulator:") ? .emulator(String(id.dropFirst("emulator:".count))) : .device(id)
    }

    /// The Device's apps from `scrcpy --list-apps` (about 5 s), cached for the session. `refresh`
    /// reads them again.
    public func listApps(_ id: DeviceID, refresh: Bool = false) async -> Result<[AndroidApp], AppListError> {
        if !refresh, let cached = appLists[id] { return .success(cached) }
        guard let adb = tools.url(.adb), let scrcpy = tools.url(.scrcpy) else { return .failure(.noTools) }
        guard let serial = adbSerial(for: appTarget(id)) else { return .failure(.notConnected(displayName(of: appTarget(id)))) }
        var environment = ProcessInfo.processInfo.environment
        environment["ADB"] = adb.path
        let result = await env.runner.run(scrcpy, AppListParser.arguments(adbSerial: serial), environment: environment,
                                          timeout: .seconds(45))
        let apps = AppListParser.parse(result.output)
        guard result.succeeded, !apps.isEmpty else {
            let reason = ScrcpyFailure.reason(fromLog: result.output)
                ?? CustomCommandRunner.failureDetail(result, maxLines: 2, timeout: .seconds(45))
            return .failure(.failed(reason.isEmpty ? "scrcpy listed no apps" : reason))
        }
        appLists[id] = apps
        return .success(apps)
    }

    /// The cached app list, without asking the Device.
    public func cachedApps(_ id: DeviceID) -> [AndroidApp]? { appLists[id] }

    /// The name to show for a package: from the cached list, a pinned or recent app, or the
    /// package itself. Never runs `--list-apps`.
    func appName(for package: String, on id: DeviceID) -> String {
        let device = configManager.config.device(id)
        return AppNames.name(for: package, apps: appLists[id],
                             remembered: (device?.pinnedApps ?? []) + (device?.recentApps ?? []))
    }

    /// Opens an app in an App Window (nil package: a Desktop), connecting first if needed.
    /// Returns the scrcpy pid, or nil with `message` set.
    @discardableResult
    public func openApp(_ id: DeviceID, package: String?, name: String? = nil) async -> Int32? {
        guard env.allowsChanges else { return nil }
        guard let adb = tools.url(.adb), let scrcpy = tools.url(.scrcpy) else {
            message = "App Windows need adb and scrcpy"
            publish()
            return nil
        }
        message = nil
        if configManager.config.device(id).map(isConnected) == false {
            await connect(id, userInitiated: true)
        }
        guard let serial = adbSerial(for: appTarget(id)) else {
            if message == nil { message = "\(displayName(of: appTarget(id))) is not connected" }
            publish()
            return nil
        }
        let config = configManager.config
        let deviceName = displayName(of: appTarget(id))
        let appName = package.map { name ?? appName(for: $0, on: id) }
        let title = AppWindow.title(appName: appName, deviceName: deviceName)
        let logFile = scrcpyLogFile("app-" + id)
        let offset = Self.fileSize(logFile)
        // The app's icon (about a second the first time), with those of the apps the menu lists.
        if let package {
            let listed = config.device(id).map { ($0.pinnedApps + $0.recentApps).map(\.package) } ?? []
            await loadAppIcons(id, packages: [package] + listed)
        }
        let switches = appWindowSwitches(id)
        // A Desktop is a desktop-shaped screen that follows its window. An app gets a screen of
        // exactly the Device's own size and density, in a window as tall as a Mirroring window:
        // some apps (MIUI's Settings) lay out for the Device's density whatever the virtual
        // screen says, and look right only at the Device's own size.
        var args: [String]
        let phone = package == nil ? nil : await deviceScreen(adb: adb, serial: serial)
        if let phone {
            let placement = AppWindow.placement(id, package: package)
            args = AppWindow.arguments(package: package, title: title, adbSerial: serial, size: phone.size,
                                       dpi: config.appWindowDPI ?? phone.density, switches: switches, flexible: false,
                                       windowHeight: placement.isEmpty ? env.mirrorWindowHeight() : nil) + placement
        } else {
            let shape = package == nil ? AppWindow.desktopShape : AppWindow.phoneShape
            args = AppWindow.arguments(package: package, title: title, adbSerial: serial, size: env.appWindowSize(shape),
                                       dpi: config.appWindowDPI ?? AppWindow.defaultDPI, switches: switches)
        }
        do {
            let pid = try spawnScrcpy(scrcpy, adb: adb, arguments: args, logFile: logFile,
                                      icon: package.flatMap { cachedIcon(id, package: $0) })
            log.info("App Window \(pid) opened with \(args.joined(separator: " "), privacy: .private)")
            appWindows[pid] = AppWindowSession(pid: pid, deviceID: id, package: package, title: title, audio: switches.audio, wantsAudio: appWindowSwitches(id, ignoreOwner: true).audio)
            exitWatcher.watch(pid) { [weak self] status in
                guard let self else { return }
                Task { await self.appWindowClosed(pid, status: status, logFile: logFile, offset: offset) }
            }
            if let package, let appName {
                let ref = AppRef(package: package, name: appName)
                configManager.update { $0.updateDevice(id) { $0.noteOpened(ref) } }
            }
            touch(id)
            publish()
            return pid
        } catch {
            message = "Could not start scrcpy: \(error)"
            publish()
            return nil
        }
    }

    /// The switches a new App Window on this target starts with: the Device's own (its overrides
    /// over its default Profile), or the Everyday Profile's for an emulator. Audio is left to the
    /// session that already plays it: two scrcpy processes would play the same sound twice.
    func appWindowSwitches(_ id: DeviceID, ignoreOwner: Bool = false) -> AppWindow.Switches {
        let config = configManager.config
        let effective = config.device(id).map { $0.overrides.effective(for: config.defaultProfile(for: $0)) }
            ?? EffectiveSwitches(options: config.everydayProfile?.options ?? [])
        let audioTaken = !ignoreOwner && audioOwner(id) != nil
        return AppWindow.Switches(audio: effective.audio && !audioTaken, alwaysOnTop: effective.alwaysOnTop,
                                  stayAwake: effective.stayAwake)
    }

    /// An App Window's scrcpy exited. App Windows are never restarted; a failure is reported.
    func appWindowClosed(_ pid: Int32, status: Int32?, logFile: URL?, offset: UInt64) {
        guard let session = appWindows.removeValue(forKey: pid) else { return }
        reconcileAudio(session.deviceID)
        eventHandler?(.appWindowClosed(title: session.title, pid: pid, status: status))
        if MirrorRestartPolicy.isFailure(status), !session.closeRequested {
            let reason = ScrcpyFailure.reason(fromLog: Self.logTail(logFile, from: offset))
            message = "\(session.title) ended with an error" + (reason.map { ": \($0)" } ?? " (\(status ?? -1))")
            log.notice("App Window \(pid) exited with \(status ?? -1)")
        }
        publish()
    }

    /// Closes an App Window like closing its window (SIGTERM); the app ends with its virtual screen.
    public func closeAppWindow(_ pid: Int32) {
        guard var session = appWindows[pid] else { return }
        session.closeRequested = true
        appWindows[pid] = session
        kill(pid, SIGTERM)
        publish()
    }

    /// The pids of the Device's open App Windows.
    public func appWindowPIDs(_ id: DeviceID) -> [Int32] {
        appWindows.values.filter { $0.deviceID == id }.map(\.pid)
    }

    /// Pins the app to the top of "Open App", or unpins it.
    public func togglePin(_ id: DeviceID, app: AppRef) {
        change(id) { $0.togglePin(app) }
    }

    // MARK: Keyboard and mouse only

    /// "Use Mac Keyboard & Mouse": `scrcpy --otg` for a Device connected by USB.
    public func useKeyboardAndMouse(_ id: DeviceID) {
        guard env.allowsChanges, otgSessions[id] == nil else { return }
        guard let adb = tools.url(.adb), let scrcpy = tools.url(.scrcpy) else {
            message = "This needs scrcpy"
            publish()
            return
        }
        guard let usb = connectionsFor(id).first(where: { $0.route == .usb && $0.state.isOnline }) else {
            message = "Connect \(displayName(of: .device(id))) by USB to use this Mac's keyboard and mouse"
            publish()
            return
        }
        message = nil
        let name = displayName(of: .device(id))
        let logFile = scrcpyLogFile("otg-" + id)
        let offset = Self.fileSize(logFile)
        do {
            let pid = try spawnScrcpy(scrcpy, adb: adb, arguments: OtgMode.arguments(usbSerial: usb.id, title: "Keyboard & Mouse · \(name)"),
                                      logFile: logFile)
            otgSessions[id] = OtgSession(pid: pid)
            exitWatcher.watch(pid) { [weak self] status in
                guard let self else { return }
                Task { await self.keyboardAndMouseEnded(id, pid: pid, status: status, logFile: logFile, offset: offset) }
            }
        } catch {
            message = "Could not start scrcpy: \(error)"
        }
        publish()
    }

    public func stopKeyboardAndMouse(_ id: DeviceID) {
        guard var session = otgSessions[id] else { return }
        session.stopRequested = true
        otgSessions[id] = session
        kill(session.pid, SIGTERM)
        publish()
    }

    func keyboardAndMouseEnded(_ id: DeviceID, pid: Int32, status: Int32?, logFile: URL?, offset: UInt64) {
        guard let session = otgSessions[id], session.pid == pid else { return }
        otgSessions[id] = nil
        if MirrorRestartPolicy.isFailure(status), !session.stopRequested {
            let reason = ScrcpyFailure.reason(fromLog: Self.logTail(logFile, from: offset))
            message = "Keyboard & Mouse for \(displayName(of: .device(id))) ended" + (reason.map { ": \($0)" } ?? " (\(status ?? -1))")
        }
        publish()
    }
}

extension DeviceManager {
    public func audioOwner(_ id: DeviceID) -> Int32? {
        if let session = sessions[appTarget(id)], session.audio { return session.pid }
        return audioHelpers[id] ?? appWindows.values.first { $0.deviceID == id && $0.audio }?.pid
    }

    func reconcileAudio(_ id: DeviceID) {
        let target = appTarget(id)
        let needed = sessions[target]?.wantsAudio == true || appWindows.values.contains {
            $0.deviceID == id && !$0.closeRequested && $0.wantsAudio
        }
        if !needed {
            if let pid = audioHelpers[id] {
                kill(pid, SIGTERM)
                Task {
                    try? await Task.sleep(for: Self.windowlessStopGrace)
                    if audioHelpers[id] == pid { kill(pid, SIGKILL) }
                }
            }
            return
        }
        guard audioOwner(id) == nil, let adb = tools.url(.adb), let scrcpy = tools.url(.scrcpy),
              let serial = adbSerial(for: target) else { return }
        do {
            let pid = try spawnScrcpy(scrcpy, adb: adb, arguments: MediaMode.output.options + ["--serial=" + serial], logFile: nil)
            audioHelpers[id] = pid
            exitWatcher.watch(pid) { [weak self] _ in
                Task { await self?.audioEnded(id, pid: pid) }
            }
        } catch { message = "Could not resume Audio" }
    }

    private func audioEnded(_ id: DeviceID, pid: Int32) {
        if audioHelpers[id] == pid { audioHelpers[id] = nil }
    }
}

extension DeviceManager {
    /// The Device's own screen size and density, asked in one command.
    func deviceScreen(adb: URL, serial: String) async -> (size: AppWindow.Size, density: Int)? {
        let result = await env.runner.run(adb, ["-s", serial, "shell", "wm size; wm density"], timeout: .seconds(3))
        guard let size = AppWindow.screenShape(wmSize: result.stdout),
              let density = AppWindow.screenDensity(wmDensity: result.stdout) else { return nil }
        return (size, density)
    }
}
