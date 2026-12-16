import Foundation

/// Simulator actions besides booting, which the menu offers.
public enum SimulatorAction: String, Sendable, Codable {
    case boot
    case shutDown
    case erase
    case open
}

/// Android emulators and iOS simulators. They are never remembered as Known Devices, never
/// Scanned, Paired or given a Pinned Port.
extension DeviceManager {
    static let xcrun = URL(fileURLWithPath: "/usr/bin/xcrun")

    /// Reads the AVD list and the simulator list side by side; each publishes when it lands.
    public func refreshVirtualDevices() async {
        async let emulators: Void = refreshEmulatorList()
        async let simulators: Void = refreshSimulators()
        _ = await (emulators, simulators)
    }

    public func refreshEmulatorList() async {
        guard let emulator = tools.url(.emulator) else {
            avds = []
            publish()
            return
        }
        let result = await env.runner.run(emulator, ["-list-avds"], timeout: .seconds(5))
        if result.succeeded {
            avds = EmulatorParser.parseAVDs(result.stdout)
        } else {
            // A timeout keeps the last list rather than emptying the menu.
            log.error("emulator -list-avds failed: \(result.output, privacy: .public)")
        }
        publish()
    }

    public func refreshSimulators() async {
        let result = await env.runner.run(Self.xcrun, SimctlParser.listArguments, timeout: .seconds(8))
        if result.timedOut {
            log.error("simctl list timed out")
        } else if result.succeeded, let list = SimctlParser.parse(result.stdout) {
            simulators = list
            simulatorsAvailable = true
        } else {
            // No Xcode (xcrun fails) or a broken install: hide the simulators with one hint row.
            simulators = []
            simulatorsAvailable = false
        }
        publish()
    }

    // MARK: Emulators

    func emulatorKey(_ connection: AdbConnection) -> String {
        connection.id + "#" + (connection.transportID ?? "")
    }

    /// Asks each new `emulator-NNNN` connection for its AVD name. Cached per transport while it is
    /// online, so a running emulator is asked once. An offline entry is asked again each time: it
    /// is either booting, or a stopped emulator adb has not dropped yet, whose console refuses at once.
    func nameEmulators(adb: URL) async {
        let keys = Set(emulatorConnections.filter(\.state.isOnline).map(emulatorKey))
        emulatorNames = emulatorNames.filter { keys.contains($0.key) }
        for connection in emulatorConnections where emulatorNames[emulatorKey(connection)] == nil {
            let result = await env.runner.run(adb, ["-s", connection.id, "emu", "avd", "name"], timeout: .seconds(3))
            if result.succeeded, let name = EmulatorParser.parseAVDName(result.stdout) {
                emulatorNames[emulatorKey(connection)] = name
            }
        }
    }

    func runningEmulator(_ avd: String) -> AdbConnection? {
        emulatorConnections.first { emulatorNames[emulatorKey($0)] == avd }
    }

    func emulatorRows(shared: [Int]) -> [EmulatorRow] {
        var names = Set(avds)
        for connection in emulatorConnections {
            if let name = emulatorNames[emulatorKey(connection)] { names.insert(name) }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
            let connection = runningEmulator(name)
            let status: EmulatorStatus
            if let connection {
                status = stoppingEmulators.contains(name) ? .stopping : connection.state.isOnline ? .running : .starting
            } else {
                status = startingEmulators.contains(name) ? .starting : .stopped
            }
            let active = connection.flatMap { activeReverses[$0.id] } ?? []
            let session = sessions[.emulator(name)]
            var row = EmulatorRow(name: name, status: status, adbSerial: connection?.id,
                                  portReverses: PortReverses.rows(shared: shared, own: [], active: active),
                                  isMirroring: session != nil, isRecording: session?.recordingPath != nil)
            row.isStopping = session?.stopRequested == true
            return row
        }
    }

    /// Starts the AVD detached, like scrcpy, on a chosen console port so its adb serial is known,
    /// then waits for adb to see it (no polling: `adb wait-for-device` blocks) and refreshes, which
    /// applies the shared Port Reverses.
    public func startEmulator(_ avd: String, mode: EmulatorStartMode = .normal) async {
        guard env.allowsChanges else { return }
        guard let emulator = tools.url(.emulator) else {
            message = Tool.emulator.installHint
            publish()
            return
        }
        guard !startingEmulators.contains(avd), runningEmulator(avd) == nil else { return }
        let used = Set(emulatorConnections.compactMap { EmulatorParser.consolePort(ofSerial: $0.id) })
        let port = EmulatorParser.freeConsolePort(used: used)
        let logFile = env.logDirectory.map { dir -> URL in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("emulator-\(ScrcpyArguments.fileSafe(avd)).log")
        }
        let pid: Int32
        do {
            pid = try DetachedProcess.spawn(emulator, arguments: EmulatorParser.startArguments(avd: avd, port: port, mode: mode),
                                            environment: ProcessInfo.processInfo.environment, logFile: logFile)
        } catch {
            message = "Could not start \(avd): \(error)"
            publish()
            return
        }
        log.info("emulator \(pid) started for \(avd, privacy: .public) on \(port) (\(mode.rawValue, privacy: .public))")
        message = nil
        startingEmulators.insert(avd)
        publish()
        exitWatcher.watch(pid) { [weak self] status in
            guard let self else { return }
            Task { await self.emulatorExited(avd, status: status) }
        }
        if let adb = tools.url(.adb) {
            _ = await env.runner.run(adb, ["-s", "emulator-\(port)", "wait-for-device"], timeout: .seconds(180))
        }
        startingEmulators.remove(avd)
        await refresh()
    }

    private func emulatorExited(_ avd: String, status: Int32?) async {
        let wasStarting = startingEmulators.remove(avd) != nil
        if wasStarting, let status, status != 0 {
            message = "Emulator \(avd) exited with an error (\(status))"
        }
        await refresh()
    }

    /// `adb emu kill`, then waits for adb to drop the emulator.
    public func stopEmulator(_ avd: String) async {
        guard env.allowsChanges, let adb = tools.url(.adb), let connection = runningEmulator(avd) else { return }
        stoppingEmulators.insert(avd)
        publish()
        let result = await env.runner.run(adb, ["-s", connection.id, "emu", "kill"], timeout: .seconds(10))
        if result.succeeded {
            _ = await env.runner.run(adb, ["-s", connection.id, "wait-for-disconnect"], timeout: .seconds(30))
        } else {
            message = "Could not stop \(avd): \(CustomCommandRunner.failureDetail(result))"
        }
        stoppingEmulators.remove(avd)
        await refresh()
    }

    // MARK: Simulators

    public func simulatorAction(_ udid: String, _ action: SimulatorAction) async {
        guard env.allowsChanges, let sim = simulators.first(where: { $0.udid == udid }) else { return }
        message = nil
        let arguments: [String]
        let transition: String?
        switch action {
        case .boot:
            arguments = ["simctl", "boot", udid]
            transition = "Booting"
        case .shutDown:
            arguments = ["simctl", "shutdown", udid]
            transition = "Shutting Down"
        case .erase:
            guard sim.isShutdown else {
                message = "Shut down \(sim.name) before erasing it"
                publish()
                return
            }
            arguments = ["simctl", "erase", udid]
            transition = "Erasing"
        case .open:
            let result = await env.runner.run(URL(fileURLWithPath: "/usr/bin/open"),
                                              ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid], timeout: .seconds(10))
            if !result.succeeded { message = "Could not open Simulator: \(CustomCommandRunner.failureDetail(result))" }
            await refreshSimulators()
            return
        }
        simulatorTransitions[udid] = transition
        publish()
        let result = await env.runner.run(Self.xcrun, arguments, timeout: .seconds(90))
        simulatorTransitions[udid] = nil
        if !result.succeeded {
            message = "\(sim.name): \(CustomCommandRunner.failureDetail(result))"
        }
        await refreshSimulators()
    }
}
