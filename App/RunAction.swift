import DroidbarCore
import Foundation

/// `--run-action <action> <argument…>`: runs one Virtual Device or Custom Command action through
/// the same `DeviceManager` code the menu uses, waits for it, and exits. For checking work from
/// the command line; it changes things, so use it with a temporary `--config`.
enum RunAction {
    static let usage = """
    usage: Droidbar --run-action <action> [--config <path>]
      boot-simulator <udid> | shutdown-simulator <udid>
      start-emulator <avd> | stop-emulator <avd>
      run-command <index> device|emulator|simulator <id>
    """

    static func run(arguments: [String]) async -> Int32 {
        guard let index = arguments.firstIndex(of: "--run-action") else { return fail(usage) }
        let rest = Array(arguments[(index + 1)...].prefix { $0 != "--config" })
        guard rest.count >= 2 else { return fail(usage) }
        let manager = DeviceManager(configFile: AppDelegate.configFile(arguments: arguments),
                                    environment: .init(logDirectory: AppDelegate.logDirectory))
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
        default:
            return fail(usage)
        }
        if let message = await manager.snapshot().message { return fail(message) }
        print("done")
        return 0
    }

    private static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        return 1
    }
}
