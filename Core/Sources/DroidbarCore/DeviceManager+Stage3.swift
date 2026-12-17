import Foundation

/// Something the app should tell the user about outside the menu.
public enum ManagerEvent: Sendable, Equatable {
    /// A recording session ended. `saved` is false when scrcpy left no file; `cleanExit` is false
    /// when scrcpy did not exit with status 0, so the file may not be finalized.
    case recordingFinished(path: String, saved: Bool, cleanExit: Bool, name: String)
    /// Mirroring failed and the automatic restarts ran out.
    case mirroringGaveUp(name: String, detail: String)
    /// A scrcpy session started; `attempt` is 0 unless it is an automatic restart.
    case sessionStarted(name: String, pid: Int32, attempt: Int)
    /// A scrcpy session ended, with what the restart rule decided.
    case sessionEnded(name: String, pid: Int32, status: Int32?, decision: MirrorRestartPolicy.Decision)
    /// Mirroring failed as soon as it started (the Profile cannot work on this Device); not restarted.
    case mirroringFailed(name: String, detail: String)
    /// A notification from a Device with Notification Mirroring on, to show on this Mac.
    case notification(MirroredNotification)
    /// An App Window's scrcpy exited.
    case appWindowClosed(title: String, pid: Int32, status: Int32?)
}

/// The config file as the Settings window shows it.
public struct ConfigState: Sendable, Equatable {
    public var config: Config
    /// Why the file cannot be used; the window disables editing while this is set.
    public var problem: String?
    public var path: String
}

// MARK: Emulator sessions

extension DeviceManager {
    /// Mirrors a running emulator with the Everyday Profile (or the named one).
    public func mirrorEmulator(_ avd: String, profile: String? = nil) {
        pendingRestarts[.emulator(avd)] = nil
        message = nil
        startEmulatorSession(avd, profile: profile, recording: false, restartAttempt: 0)
        publish()
    }

    /// Records a running emulator with the Everyday Profile into the recordings folder.
    public func recordEmulator(_ avd: String) {
        pendingRestarts[.emulator(avd)] = nil
        message = nil
        startEmulatorSession(avd, profile: nil, recording: true, restartAttempt: 0)
        publish()
    }

    @discardableResult
    func startEmulatorSession(_ avd: String, profile profileName: String?, recording: Bool, restartAttempt: Int) -> Bool {
        guard env.allowsChanges else { return false }
        guard tools.url(.adb) != nil, tools.url(.scrcpy) != nil else {
            message = "Mirroring needs adb and scrcpy"
            return false
        }
        guard let connection = runningEmulator(avd), connection.state.isOnline else {
            message = "\(avd) is not running"
            return false
        }
        let config = configManager.config
        guard let profile = profileName.flatMap(config.profile(named:)) ?? config.everydayProfile
        else {
            message = "No Profiles in the config file"
            return false
        }
        return launch(.emulator(avd), adbSerial: connection.id, name: avd, profile: profile, overrides: MirrorOverrides(),
                      recording: recording, restartAttempt: restartAttempt)
    }

    /// Starts recording, or the Mirroring session that records, for either kind of target.
    public func record(_ target: AndroidTarget) async {
        switch target {
        case let .device(id): await record(id)
        case let .emulator(avd): recordEmulator(avd)
        }
    }

    /// A scrcpy session is running for the target.
    public func hasSession(_ target: AndroidTarget) -> Bool {
        sessions[target] != nil
    }

    public func isRecording(_ target: AndroidTarget) -> Bool {
        sessions[target]?.recordingPath != nil
    }

    /// The file the target's session is recording to.
    public func recordingPath(_ target: AndroidTarget) -> String? {
        sessions[target]?.recordingPath
    }

    /// Hotkey: mirrors the Known Device used most recently, or returns the pid of its scrcpy
    /// window to bring to the front when it is already Mirroring.
    public func mirrorMostRecentlyUsed() async -> Int32? {
        reloadConfig()
        guard let device = configManager.config.mostRecentlyUsedDevice else {
            message = "No Device has been mirrored yet"
            publish()
            return nil
        }
        return await primaryAction(device.id)
    }
}

// MARK: Screenshots and APKs

extension DeviceManager {
    /// The adb transport name to use for a target, when it is online.
    func adbSerial(for target: AndroidTarget) -> String? {
        switch target {
        case let .device(id):
            let keep = ConnectionChooser.choose(connectionsFor(id).filter(\.state.isOnline)).keep
            // A Device adb sees that is not remembered yet has the id `adb:<transport>`.
            return keep?.id ?? (id.hasPrefix("adb:") ? String(id.dropFirst(4)) : nil)
        case let .emulator(avd):
            return runningEmulator(avd).flatMap { $0.state.isOnline ? $0.id : nil }
        }
    }

    /// `adb exec-out screencap -p`: the screen as PNG data.
    public func screenshot(_ target: AndroidTarget) async -> Result<Data, ScreenshotError> {
        guard let adb = tools.url(.adb) else { return .failure(.noAdb) }
        guard let serial = adbSerial(for: target) else { return .failure(.notConnected(displayName(of: target))) }
        let result = await env.runner.runForData(adb, Screenshot.arguments(adbSerial: serial), timeout: .seconds(20))
        guard result.succeeded else {
            return .failure(.failed(CustomCommandRunner.failureDetail(result.textResult, maxLines: 2, timeout: .seconds(20))))
        }
        guard Screenshot.isPNG(result.stdout) else { return .failure(.notPNG) }
        return .success(result.stdout)
    }

    /// `adb -s <serial> install -r <apk>`, with a 180 s timeout.
    public func installAPK(at path: String, on target: InstallTarget) async -> InstallOutcome {
        let apkName = (path as NSString).lastPathComponent
        guard let adb = tools.url(.adb) else {
            return InstallOutcome(apkName: apkName, targetName: target.name, succeeded: false, detail: "Installing needs adb")
        }
        log.info("installing \(apkName, privacy: .private) on \(target.adbSerial, privacy: .private)")
        let result = await env.runner.run(adb, ApkInstall.arguments(adbSerial: target.adbSerial, path: path), timeout: ApkInstall.timeout)
        let succeeded = ApkInstall.succeeded(result)
        log.info("adb install exited \(result.exitCode), succeeded \(succeeded)")
        return InstallOutcome(apkName: apkName, targetName: target.name, succeeded: succeeded,
                              detail: succeeded ? "" : CustomCommandRunner.failureDetail(result, timeout: ApkInstall.timeout))
    }
}

// MARK: Settings

extension DeviceManager {
    /// Re-reads the config file for the Settings window.
    public func configState() -> ConfigState {
        reloadConfig()
        return ConfigState(config: configManager.config, problem: configManager.problem, path: configManager.file.url.path)
    }

    /// Applies a Settings edit to freshly read settings and saves them. Refused, with nothing
    /// changed, when the file has a problem or the edit is invalid.
    @discardableResult
    public func editConfig(_ change: @Sendable (inout Config) throws -> Void) throws -> ConfigState {
        guard env.allowsChanges else { throw ConfigEditError.readOnly }
        configManager.reload()
        if let problem = configManager.problem { throw ConfigEditError.notSaved(problem) }
        var failure: (any Error)?
        let saved = configManager.update { config in
            var edited = config
            do {
                try change(&edited)
                config = edited
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        tools = env.resolver.resolveAll(configManager.config.tools)
        publish()
        guard saved else { throw ConfigEditError.notSaved(configManager.problem ?? "The config file could not be saved.") }
        return ConfigState(config: configManager.config, problem: configManager.problem, path: configManager.file.url.path)
    }
}
