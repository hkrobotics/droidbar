import DroidbarCore
import Foundation

/// `--run-action <action> <argument…>`: runs one action through the same `DeviceManager` code the
/// menu uses, waits for it, and exits. For checking work from the command line; it changes
/// things, so use it with a temporary `--config`.
enum RunAction {
    static let usage = """
    usage: Droidbar --run-action <action> [--config <path>]
      boot-simulator <udid> | shutdown-simulator <udid>
      start-emulator <avd> | stop-emulator <avd>
      run-command <index> device|emulator|simulator <id>
      screenshot device|emulator <id> <output.png>
      record device|emulator <id> <seconds>
      mirror device|emulator <id> <seconds>
      install-apk <path.apk> [<adb serial>]
    """

    static func run(arguments: [String]) async -> Int32 {
        guard let index = arguments.firstIndex(of: "--run-action") else { return fail(usage) }
        let rest = Array(arguments[(index + 1)...].prefix { $0 != "--config" })
        guard rest.count >= 2 else { return fail(usage) }
        let manager = DeviceManager(configFile: AppDelegate.configFile(arguments: arguments),
                                    environment: .init(logDirectory: AppDelegate.logDirectory))
        let (events, continuation) = AsyncStream.makeStream(of: Item.self)
        await manager.setEventHandler { continuation.yield(.event($0)) }
        async let devices: Void = manager.refresh()
        async let virtual: Void = manager.refreshVirtualDevices()
        _ = await (devices, virtual)

        let target = rest[1]
        switch rest[0] {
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
            await manager.record(android)
            guard let path = await manager.recordingPath(android) else {
                return fail(await manager.snapshot().message ?? "recording did not start")
            }
            print("recording to \(path)")
            try? await Task.sleep(for: .seconds(seconds))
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
            switch android {
            case let .device(id): await manager.mirror(id, profile: nil)
            case let .emulator(avd): await manager.mirrorEmulator(avd)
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
        }
    }

    private static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        return 1
    }
}
