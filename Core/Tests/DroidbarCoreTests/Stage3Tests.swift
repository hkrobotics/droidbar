import Foundation
import Testing
@testable import DroidbarCore

struct MirrorRestartTests {
    let policy = MirrorRestartPolicy()

    @Test(arguments: [Int32(0), 128 + SIGTERM, 128 + SIGINT, 128 + SIGKILL, 128 + SIGHUP])
    func `a clean exit or a deliberate signal never restarts`(status: Int32) {
        #expect(policy.decide(exitStatus: status, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(2)) == .stay)
    }

    @Test(arguments: [Int32(1), 2, 128 + SIGSEGV, 128 + SIGABRT])
    func `a failure restarts`(status: Int32) {
        #expect(policy.decide(exitStatus: status, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(5))
            == .restart(attempt: 1, delay: .seconds(1)))
    }

    @Test func `an unknown status (not our child) never restarts`() {
        #expect(policy.decide(exitStatus: nil, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(2)) == .stay)
    }

    @Test func `Stop Mirroring never restarts, even after an error`() {
        #expect(policy.decide(exitStatus: 2, stoppedByUser: true, isRecording: false, previousAttempts: 0, ranFor: .seconds(2)) == .stay)
    }

    @Test func `a recording is never restarted`() {
        #expect(policy.decide(exitStatus: 2, stoppedByUser: false, isRecording: true, previousAttempts: 0, ranFor: .seconds(2)) == .stay)
    }

    @Test func `attempts count up with increasing delays, then give up`() {
        let decisions = (0...3).map {
            policy.decide(exitStatus: 2, stoppedByUser: false, isRecording: false, previousAttempts: $0, ranFor: .seconds(3))
        }
        #expect(decisions == [
            .restart(attempt: 1, delay: .seconds(1)),
            .restart(attempt: 2, delay: .seconds(2)),
            .restart(attempt: 3, delay: .seconds(4)),
            .giveUp,
        ])
    }

    @Test func `a session that ran 30 s resets the count`() {
        #expect(policy.decide(exitStatus: 2, stoppedByUser: false, isRecording: false, previousAttempts: 3, ranFor: .seconds(30))
            == .restart(attempt: 1, delay: .seconds(1)))
        #expect(policy.decide(exitStatus: 2, stoppedByUser: false, isRecording: false, previousAttempts: 3, ranFor: .seconds(29)) == .giveUp)
    }
}

struct RecordingTests {
    let date = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00:00 UTC

    @Test func `the path is folder, safe name and timestamp`() {
        let path = RecordingPath.make(folder: "~/Movies/Droidbar/", name: "My/Phone: 1", date: date, homeDirectory: "/Users/me",
                                      timeZone: TimeZone(identifier: "UTC")!)
        #expect(path == "/Users/me/Movies/Droidbar/My-Phone- 1-20270115-080000.mp4")
    }

    @Test func `an empty name still gives a file name`() {
        let path = RecordingPath.make(folder: "/tmp/rec", name: "  ", date: date, homeDirectory: "/h", timeZone: TimeZone(identifier: "UTC")!)
        #expect(path == "/tmp/rec/recording-20270115-080000.mp4")
    }

    @Test func `recording arguments replace a Profile's own record option`() {
        let profile = Profile(name: "Record", options: ["--max-size=1080", "--record={recordings}/{name}-{timestamp}.mp4"])
        let context = ScrcpyArguments.Context(nickname: "Pixel", adbSerial: "emulator-5554", recordingsFolder: "/r",
                                              date: date, homeDirectory: "/h")
        let args = ScrcpyArguments.buildRecording(profile: profile, overrides: MirrorOverrides(), context: context, path: "/r/x.mp4")
        #expect(args.filter { $0.hasPrefix("--record") } == ["--record=/r/x.mp4"])
        #expect(args.contains("--serial=emulator-5554"))
        #expect(RecordingPath.recordedFile(in: args) == "/r/x.mp4")
        #expect(ScrcpyArguments.recordingDirectory(in: args) == "/r")
        #expect(RecordingPath.recordedFile(in: ["--max-fps=60"]) == nil)
    }
}

struct ScreenshotTests {
    @Test func `PNG magic bytes are recognised`() {
        #expect(Screenshot.isPNG(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])))
        #expect(!Screenshot.isPNG(Data("error: device offline".utf8)))
        #expect(!Screenshot.isPNG(Data()))
    }

    @Test func `a screenshot of a device that is not connected fails clearly`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner(["devices -l": "List of devices attached\n\n"])
        let manager = try Stage2ManagerTests().makeManager(dir, runner: runner, config: Config(devices: [DeviceConfig(serial: "ABC", nickname: "Desk")]))
        await manager.refresh()
        let result = await manager.screenshot(.device("ABC"))
        #expect(result == .failure(.notConnected("Desk")))
    }

    @Test func `text that is not PNG is rejected`() async throws {
        let dir = try TempDir()
        let runner = Stage2ManagerTests().baseRunner()
        runner.set("emulator-5554 exec-out", "not a png")
        let manager = try Stage2ManagerTests().makeManager(dir, runner: runner, config: Config())
        await manager.refresh()
        #expect(await manager.screenshot(.emulator("Medium_Phone")) == .failure(.notPNG))
        #expect(runner.calls.withLock { $0 }.contains(["-s", "emulator-5554", "exec-out", "screencap", "-p"]))
    }
}

struct ApkInstallTests {
    func device(_ id: String, _ status: DeviceStatus, serial: String?) -> DeviceRow {
        DeviceRow(id: id, name: id, serial: id, kind: .phone, kindOverridden: false, status: status, route: .usb,
                  adbSerial: serial, address: nil, isRemembered: true, isPending: false, autoConnect: true,
                  pinnedPort: false, defaultProfile: nil, overrides: MirrorOverrides(), lastUsed: nil, mirroringPID: nil)
    }

    func snapshot(devices: [DeviceRow], emulators: [EmulatorRow] = []) -> Snapshot {
        var s = Snapshot.empty
        s.devices = devices
        s.emulators = emulators
        return s
    }

    @Test func `no Connected Device or running emulator means none`() {
        let s = snapshot(devices: [device("A", .notConnected, serial: nil), device("B", .unauthorized, serial: "B")],
                         emulators: [EmulatorRow(name: "Pixel", status: .stopped)])
        #expect(ApkInstall.choose(in: s) == .none)
    }

    @Test func `one target installs there`() {
        let s = snapshot(devices: [device("A", .mirroring, serial: "1.2.3.4:5555")],
                         emulators: [EmulatorRow(name: "Pixel", status: .starting, adbSerial: "emulator-5554")])
        #expect(ApkInstall.choose(in: s) == .one(InstallTarget(name: "A", adbSerial: "1.2.3.4:5555")))
    }

    @Test func `several targets ask, Devices first`() {
        let s = snapshot(devices: [device("A", .connected, serial: "USB1")],
                         emulators: [EmulatorRow(name: "Pixel", status: .running, adbSerial: "emulator-5554")])
        #expect(ApkInstall.choose(in: s) == .choose([InstallTarget(name: "A", adbSerial: "USB1"),
                                                    InstallTarget(name: "Pixel", adbSerial: "emulator-5554")]))
    }

    @Test func `only APKs are accepted and failures are recognised`() {
        #expect(ApkInstall.apks(["/a/app.apk", "/a/App.APK", "/a/notes.txt"]) == ["/a/app.apk", "/a/App.APK"])
        #expect(ApkInstall.arguments(adbSerial: "S", path: "/a/app.apk") == ["-s", "S", "install", "-r", "/a/app.apk"])
        #expect(ApkInstall.succeeded(ProcessResult(exitCode: 0, stdout: "Performing Streamed Install\nSuccess\n")))
        #expect(!ApkInstall.succeeded(ProcessResult(exitCode: 0, stdout: "Failure [INSTALL_FAILED_OLDER_SDK]")))
        #expect(!ApkInstall.succeeded(ProcessResult(exitCode: 1, stdout: "", stderr: "adb: failed to install")))
    }

    @Test func `install runs adb with the target serial`() async throws {
        let dir = try TempDir()
        let runner = Stage2ManagerTests().baseRunner()
        runner.set("emulator-5554 install", "Success\n")
        let manager = try Stage2ManagerTests().makeManager(dir, runner: runner, config: Config())
        let outcome = await manager.installAPK(at: "/tmp/app.apk", on: InstallTarget(name: "Pixel", adbSerial: "emulator-5554"))
        #expect(outcome.succeeded)
        #expect(outcome.apkName == "app.apk")
        #expect(runner.calls.withLock { $0 }.contains(["-s", "emulator-5554", "install", "-r", "/tmp/app.apk"]))
    }
}

struct ProfileEditingTests {
    @Test func `options are one per line`() {
        #expect(Profile.parseOptions("--max-size=1080\n\n  --window-title=My Phone  \n--no-audio") ==
            ["--max-size=1080", "--window-title=My Phone", "--no-audio"])
        #expect(Profile.optionsText(["--a", "--b=c d"]) == "--a\n--b=c d")
    }

    @Test func `add rejects empty and duplicate names and empty options`() throws {
        var config = Config()
        try config.addProfile(name: " Tiny ", options: ["--max-size=480"])
        #expect(config.profiles.last == Profile(name: "Tiny", options: ["--max-size=480"]))
        #expect(throws: ConfigEditError.duplicateProfile("Tiny")) { try config.addProfile(name: "Tiny", options: ["--x"]) }
        #expect(throws: ConfigEditError.emptyName) { try config.addProfile(name: "  ", options: ["--x"]) }
        #expect(throws: ConfigEditError.noOptions) { try config.addProfile(name: "Empty", options: []) }
    }

    @Test func `rename follows Devices that use the Profile`() throws {
        var config = Config(devices: [DeviceConfig(serial: "A", profile: "Crisp"), DeviceConfig(serial: "B", profile: "Desk")])
        try config.renameProfile("Crisp", to: "Sharp")
        #expect(config.profile(named: "Sharp") != nil)
        #expect(config.profile(named: "Crisp") == nil)
        #expect(config.device("A")?.profile == "Sharp")
        #expect(config.device("B")?.profile == "Desk")
        #expect(throws: ConfigEditError.duplicateProfile("Desk")) { try config.renameProfile("Sharp", to: "Desk") }
        #expect(throws: ConfigEditError.noSuchProfile("Nope")) { try config.renameProfile("Nope", to: "X") }
    }

    @Test func `delete falls back to the Kind default`() throws {
        var config = Config(devices: [
            DeviceConfig(serial: "P", profile: "Crisp"),
            DeviceConfig(serial: "T", kind: .tv, profile: "Crisp"),
            DeviceConfig(serial: "L", profile: "Light"),
        ])
        try config.deleteProfile("Crisp")
        #expect(config.profile(named: "Crisp") == nil)
        #expect(config.device("P")?.profile == nil)
        #expect(config.defaultProfile(for: config.device("P")!)?.name == "Everyday")
        #expect(config.defaultProfile(for: config.device("T")!)?.name == "TV")
        #expect(config.device("L")?.profile == "Light")
    }

    @Test func `edits through the manager are saved, and refused when the file is broken`() async throws {
        let dir = try TempDir()
        let manager = try Stage2ManagerTests().makeManager(dir, runner: Stage2ManagerTests().baseRunner(), config: Config())
        try await manager.editConfig { try $0.addProfile(name: "Tiny", options: ["--max-size=480"]) }
        guard case let .loaded(saved) = dir.configFile.read() else { Issue.record("not saved"); return }
        #expect(saved.profile(named: "Tiny") != nil)

        // An invalid edit changes nothing.
        await #expect(throws: ConfigEditError.duplicateProfile("Tiny")) {
            try await manager.editConfig { try $0.addProfile(name: "Tiny", options: ["--x"]) }
        }

        try Data("{ not json".utf8).write(to: dir.configFile.url)
        let state = await manager.configState()
        #expect(state.problem != nil)
        await #expect(throws: ConfigEditError.self) {
            try await manager.editConfig { $0.recordingsFolder = "/elsewhere" }
        }
        #expect(try String(contentsOf: dir.configFile.url, encoding: .utf8) == "{ not json")
    }
}

struct ToolOverrideTests {
    @Test func `an override round-trips through the file and wins in resolution`() throws {
        let dir = try TempDir()
        var config = Config()
        config.setToolOverride(.scrcpy, "  ~/bin/scrcpy ")
        config.setToolOverride(.adb, "")
        #expect(config.tools.scrcpy == "~/bin/scrcpy")
        #expect(config.tools.adb == nil)
        try dir.configFile.write(config)
        guard case let .loaded(read) = dir.configFile.read() else { Issue.record("not read"); return }
        #expect(read.tools == config.tools)

        let resolver = ToolResolver(environment: [:], homeDirectory: "/Users/me",
                                    isExecutable: { $0 == "/Users/me/bin/scrcpy" || $0 == "/opt/homebrew/bin/scrcpy" })
        #expect(resolver.resolveAll(read.tools).scrcpy == "/Users/me/bin/scrcpy")

        var cleared = read
        cleared.setToolOverride(.scrcpy, nil)
        #expect(cleared.tools.scrcpy == nil)
        #expect(resolver.resolveAll(cleared.tools).scrcpy == "/opt/homebrew/bin/scrcpy")
    }
}

struct CustomCommandEditingTests {
    @Test func `add, update and delete validate`() throws {
        var config = Config()
        try config.addCustomCommand(CustomCommand(name: " Logcat ", command: " adb logcat ", target: .all))
        #expect(config.customCommands == [CustomCommand(name: "Logcat", command: "adb logcat", target: .all)])
        try config.updateCustomCommand(at: 0, CustomCommand(name: "Log", command: "adb logcat -d", target: .emulators))
        #expect(config.customCommands[0].target == .emulators)
        #expect(throws: ConfigEditError.emptyCommand) { try config.addCustomCommand(CustomCommand(name: "X", command: " ")) }
        #expect(throws: ConfigEditError.noSuchCommand) { try config.deleteCustomCommand(at: 3) }
        try config.deleteCustomCommand(at: 0)
        #expect(config.customCommands.isEmpty)
    }

    @Test func `the most recently used Device is found`() {
        let config = Config(devices: [
            DeviceConfig(serial: "A", lastUsed: Date(timeIntervalSince1970: 10)),
            DeviceConfig(serial: "B", lastUsed: Date(timeIntervalSince1970: 20)),
            DeviceConfig(serial: "C"),
        ])
        #expect(config.mostRecentlyUsedDevice?.serial == "B")
        #expect(Config().mostRecentlyUsedDevice == nil)
    }
}

struct Stage3MenuTests {
    @Test func `Record becomes Stop Recording without changing the menu's shape`() {
        var row = ApkInstallTests().device("A", .connected, serial: "USB1")
        var snapshot = ApkInstallTests().snapshot(devices: [row])
        snapshot.tools = [ToolStatus(tool: .adb, path: "/x/adb", installHint: ""), ToolStatus(tool: .scrcpy, path: "/x/scrcpy", installHint: "")]
        snapshot.profiles = [ProfileSummary(name: "Everyday")]
        let before = MenuBuilder.build(snapshot)
        row.status = .mirroring
        row.isRecording = true
        snapshot.devices = [row]
        let after = MenuBuilder.build(snapshot)
        #expect(MenuEntry.sameShape(before, after))
        let titles = MenuBuilder.deviceSubmenu(row, snapshot: snapshot).compactMap { entry -> String? in
            if case let .item(m) = entry { return m.title } else { return nil }
        }
        #expect(titles.contains("Stop Recording"))
        #expect(titles.contains("Screenshot to Clipboard"))
    }

    @Test func `Settings replaces Open Config File, with command-comma`() {
        let entries = MenuBuilder.appSection(Snapshot.empty)
        guard case let .item(settings) = entries[0] else { Issue.record("no item"); return }
        #expect(settings.title == "Settings…")
        #expect(settings.action == .openSettings)
        #expect(settings.keyEquivalent == ",")
    }
}
