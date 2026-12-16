import Foundation

/// What the Pair window shows when `adb pair` finishes.
public struct PairResult: Sendable, Equatable {
    public var outcome: PairOutcome
    /// True when the Device was Connected afterwards.
    public var connected: Bool

    public var message: String {
        guard outcome.isPaired else { return outcome.message }
        return connected ? "Paired and connected." : "Paired, but connecting failed. Check that Wireless debugging is on, then use Connect."
    }
}

// MARK: Pairing

extension DeviceManager {
    /// Runs `adb pair`, then connects through the usual path (`:5555`, then Scan). `deviceID` is
    /// the Device the window was opened for, if any; its last IP follows the IP that paired.
    public func pair(_ request: PairRequest, deviceID: DeviceID?) async -> PairResult {
        guard env.allowsChanges, let adb = tools.url(.adb) else {
            return PairResult(outcome: .failed("Pairing needs adb"), connected: false)
        }
        let result = await env.runner.run(adb, request.arguments, timeout: .seconds(30))
        let outcome = AdbParser.parsePair(result)
        log.info("adb pair finished: \(String(describing: outcome), privacy: .public)")
        guard outcome.isPaired else { return PairResult(outcome: outcome, connected: false) }

        let ip = request.ip
        var id: DeviceID = ""
        configManager.update { config in
            let ipTaken = config.devices.contains { $0.lastIP == ip }
            if let deviceID, let device = config.device(deviceID), device.lastIP == ip || !ipTaken {
                config.updateDevice(deviceID) { $0.lastIP = ip }
                id = device.serial ?? "pending:\(ip)"
            } else {
                id = config.addPendingDevice(ip: ip)
            }
        }
        notPaired.remove(id)
        if let deviceID { notPaired.remove(deviceID) }
        recentScanMisses[ip] = nil
        publish()
        await connect(id, userInitiated: true)
        let connected = connections.contains { $0.state.isOnline && $0.ip == ip }
            || (configManager.config.device(id).map(isConnected) ?? false)
            || (knownIDAfterConnect(pendingID: id).flatMap { configManager.config.device($0) }.map(isConnected) ?? false)
        return PairResult(outcome: outcome, connected: connected)
    }
}

// MARK: Port Reverses

extension DeviceManager {
    /// The ports a connection should have reversed: the shared list, plus the Device's own extras.
    /// Emulators get the shared list only.
    func wantedReverses(for connection: AdbConnection) -> [Int] {
        let config = configManager.config
        guard !connection.isEmulator, let device = config.devices.first(where: { belongs(connection, to: $0) }) else {
            return PortReverses.wanted(shared: config.portReverses, own: [])
        }
        return PortReverses.wanted(shared: config.portReverses, own: device.portReverses)
    }

    /// Reads `adb reverse --list` for every online connection and, when changes are allowed,
    /// adds only the wanted reverses that are missing. Nothing runs `adb reverse tcp:…` when the
    /// lists are empty or already match.
    func syncPortReverses(adb: URL) async {
        var next: [String: [ReverseRule]] = [:]
        for connection in (connections + emulatorConnections) where connection.state.isOnline {
            var active = await listReverses(adb: adb, connection.id)
            let missing = PortReverses.missing(wanted: wantedReverses(for: connection), active: active)
            if env.allowsChanges, !missing.isEmpty {
                for port in missing {
                    let result = await env.runner.run(adb, ["-s", connection.id, "reverse", "tcp:\(port)", "tcp:\(port)"],
                                                      timeout: .seconds(5))
                    if !result.succeeded {
                        log.error("adb reverse tcp:\(port) failed on \(connection.id, privacy: .private): \(result.output, privacy: .public)")
                        message = "Port Reverse tcp:\(port) failed: \(CustomCommandRunner.failureDetail(result, maxLines: 1))"
                    }
                }
                active = await listReverses(adb: adb, connection.id)
            }
            next[connection.id] = active
        }
        activeReverses = next
    }

    private func listReverses(adb: URL, _ serial: String) async -> [ReverseRule] {
        let result = await env.runner.run(adb, ["-s", serial, "reverse", "--list"], timeout: .seconds(5))
        return result.succeeded ? PortReverses.parseList(result.stdout) : []
    }

    /// Adds a port to the Device's own list, or to the shared list when `id` is nil, and applies it.
    public func addPortReverse(_ port: Int, to id: DeviceID?) async {
        guard env.allowsChanges, PortReverses.valid(port) else { return }
        configManager.update { config in
            if let id {
                config.updateDevice(id) { if !$0.portReverses.contains(port) { $0.portReverses.append(port) } }
            } else if !config.portReverses.contains(port) {
                config.portReverses.append(port)
            }
        }
        await refresh()
    }

    /// Removes a port from the Device's own list, or from the shared list when `id` is nil, and
    /// runs `adb reverse --remove` wherever it is active and no longer wanted.
    public func removePortReverse(_ port: Int, from id: DeviceID?) async {
        guard env.allowsChanges else { return }
        configManager.update { config in
            if let id {
                config.updateDevice(id) { $0.portReverses.removeAll { $0 == port } }
            } else {
                config.portReverses.removeAll { $0 == port }
            }
        }
        if let adb = tools.url(.adb) {
            let rule = ReverseRule(devicePort: port, hostPort: port)
            for connection in (connections + emulatorConnections) where connection.state.isOnline {
                guard activeReverses[connection.id]?.contains(rule) == true,
                      !wantedReverses(for: connection).contains(port) else { continue }
                _ = await env.runner.run(adb, ["-s", connection.id, "reverse", "--remove", "tcp:\(port)"], timeout: .seconds(5))
            }
        }
        await refresh()
    }
}

// MARK: Custom Commands

extension DeviceManager {
    func commandContext(_ subject: CommandSubject) -> CommandContext {
        switch subject {
        case let .device(id):
            let device = configManager.config.device(id)
            let connection = ConnectionChooser.choose(connectionsFor(id)).keep
            let name = device?.displayName ?? connection?.model?.replacingOccurrences(of: "_", with: " ")
            return CommandContext(serial: connection?.id, ip: connection?.ip ?? device?.lastIP, name: name)
        case let .emulator(avd):
            return CommandContext(serial: runningEmulator(avd)?.id, name: avd)
        case let .simulator(udid):
            return CommandContext(name: simulators.first { $0.udid == udid }?.name, udid: udid)
        }
    }

    /// Runs the Custom Command at `index` in the config for `subject`, with `zsh -lc`, and
    /// reports how it went. Returns nil when there is no such command.
    public func runCustomCommand(index: Int, subject: CommandSubject) async -> CustomCommandOutcome? {
        guard env.allowsChanges else { return nil }
        let commands = configManager.config.customCommands
        guard commands.indices.contains(index), commands[index].target.matches(subject) else { return nil }
        let command = commands[index]
        let context = commandContext(subject)
        let result = await env.runner.run(
            CustomCommandRunner.shell,
            CustomCommandRunner.arguments(command.command, context: context),
            environment: CustomCommandRunner.environment(base: ProcessInfo.processInfo.environment, adb: tools.adb, context: context),
            timeout: CustomCommandRunner.timeout
        )
        log.info("custom command \(command.name, privacy: .public) exited \(result.exitCode)")
        return CustomCommandOutcome(name: command.name, succeeded: result.succeeded,
                                    detail: result.succeeded ? "" : CustomCommandRunner.failureDetail(result))
    }
}
