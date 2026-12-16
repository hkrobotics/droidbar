import AppKit
import DroidbarCore

let arguments = CommandLine.arguments

if arguments.contains("--dump-state") {
    // Load the config, resolve tools, query devices once, print the menu's snapshot, exit.
    Task {
        let code = await DumpState.run(arguments: arguments)
        exit(code)
    }
    dispatchMain()
}

if arguments.contains("--run-action") {
    // Run one Virtual Device or Custom Command action, wait for it, exit (see SPEC.md).
    Task {
        let code = await RunAction.run(arguments: arguments)
        exit(code)
    }
    dispatchMain()
}

let app = NSApplication.shared
let delegate = AppDelegate(configFile: AppDelegate.configFile(arguments: arguments))
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
