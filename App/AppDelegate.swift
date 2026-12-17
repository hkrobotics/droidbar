import AppKit
import DroidbarCore
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let configFile: ConfigFile
    private var controller: StatusController?

    init(configFile: ConfigFile) {
        self.configFile = configFile
    }

    /// `--config <path>`, else `DROIDBAR_CONFIG`, else `~/.config/droidbar/config.json`.
    static func configFile(arguments: [String]) -> ConfigFile {
        if let index = arguments.firstIndex(of: "--config"), index + 1 < arguments.count {
            return ConfigFile(url: URL(fileURLWithPath: expandTilde(arguments[index + 1])))
        }
        return ConfigFile.fromEnvironment()
    }

    /// `~/Library/Logs/Droidbar`: scrcpy and emulator output.
    static var logDirectory: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Logs/Droidbar")
    }

    /// The manager's surroundings in the app: scrcpy logs, the icon helper and the icon cache.
    static var environment: DeviceManager.Environment {
        var environment = DeviceManager.Environment(logDirectory: logDirectory)
        environment.iconHelper = AppIconStore.helper
        environment.iconCache = AppIconStore.cache
        return environment
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Logger.app.info("Droidbar starting, config at \(self.configFile.url.path, privacy: .private)")
        controller = StatusController(configFile: configFile)
        // For checking the panel from the command line: open it as a click would, then walk
        // through pages, saving the live window's drawing after each (`--open-panel <folder>`).
        if let index = CommandLine.arguments.firstIndex(of: "--open-panel") {
            let folder = CommandLine.arguments.dropFirst(index + 1).first
            Task {
                try? await Task.sleep(for: .seconds(3))
                controller?.openMenu()
                guard let folder else { return }
                for (step, path) in [[], [1], [], [1, 2], []].enumerated() {
                    controller?.debugPanel(path: path)
                    try? await Task.sleep(for: .seconds(1))
                    controller?.debugSavePanel(to: "\(folder)/live-\(step).png")
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // scrcpy windows and adb connections are left alone on purpose.
        Logger.app.info("Droidbar quitting")
    }
}

extension Logger {
    static let app = Logger(subsystem: "com.hkumar.droidbar", category: "app")
}
