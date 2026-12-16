import DroidbarCore
import Foundation

/// `--dump-state`: prints the Snapshot the menu would show, as JSON. Never connects,
/// disconnects or edits settings; creates the default config file only if none exists.
enum DumpState {
    static func run(arguments: [String]) async -> Int32 {
        let configFile = AppDelegate.configFile(arguments: arguments)
        let manager = DeviceManager(configFile: configFile, environment: .init(allowsChanges: false))
        async let devices: Void = manager.refresh()
        async let virtual: Void = manager.refreshVirtualDevices()
        _ = await (devices, virtual)
        await manager.detectRunningMirrors()
        do {
            print(try await manager.snapshot().dumpJSON())
            return 0
        } catch {
            FileHandle.standardError.write(Data("could not encode state: \(error)\n".utf8))
            return 1
        }
    }
}
