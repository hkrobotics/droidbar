import Foundation
import Testing
@testable import DroidbarCore

struct Stage2ManagerTests {
    func makeManager(_ dir: borrowing TempDir, runner: FakeRunner, config: Config, allowsChanges: Bool = true) throws -> DeviceManager {
        var config = config
        config.tools = ToolPaths(adb: "/fake/adb", scrcpy: "/fake/scrcpy", emulator: "/fake/emulator")
        try dir.configFile.write(config)
        let env = DeviceManager.Environment(
            runner: runner,
            resolver: ToolResolver(environment: [:], homeDirectory: "/nonexistent", isExecutable: { $0.hasPrefix("/fake/") }),
            allowsChanges: allowsChanges
        )
        return DeviceManager(configFile: dir.configFile, environment: env)
    }

    static let devices = """
    List of devices attached
    USB123                 device usb:1-1 product:q model:Phone device:e transport_id:3
    emulator-5554          device product:sdk model:sdk_gphone64 device:emu64a transport_id:1

    """

    func baseRunner() -> FakeRunner {
        FakeRunner([
            "devices -l": Self.devices,
            "USB123 shell": DeviceManagerTests.identify(serial: "USB123", model: "Phone"),
            "emulator-5554 emu": "Medium_Phone\r\nOK\r\n",
            "-list-avds": "Medium_Phone\nTablet_API_35\n",
            "simctl list -j devices available": SimctlTests.fixture,
        ])
    }

    func reverseCalls(_ runner: FakeRunner) -> [[String]] {
        runner.calls.withLock { $0 }.filter { $0.count > 2 && $0[2] == "reverse" && $0[3] != "--list" }
    }

    @Test func `no Port Reverse runs when the lists are empty`() async throws {
        let dir = try TempDir()
        let runner = baseRunner()
        let manager = try makeManager(dir, runner: runner, config: Config())
        await manager.refresh()
        #expect(reverseCalls(runner).isEmpty)
        // Emulators are never remembered as Known Devices.
        guard case let .loaded(saved) = dir.configFile.read() else { Issue.record("no config"); return }
        #expect(saved.devices.map(\.serial) == ["USB123"])
    }

    @Test func `missing reverses are applied, matching ones are not re-run`() async throws {
        let dir = try TempDir()
        let runner = baseRunner()
        runner.set("USB123 reverse", "UsbFfs tcp:8081 tcp:8081\n")
        var config = Config()
        config.portReverses = [8081]
        config.devices = [DeviceConfig(serial: "USB123", portReverses: [3000])]
        let manager = try makeManager(dir, runner: runner, config: config)
        await manager.refresh()
        let calls = reverseCalls(runner)
        #expect(calls.contains(["-s", "USB123", "reverse", "tcp:3000", "tcp:3000"]))
        #expect(!calls.contains(["-s", "USB123", "reverse", "tcp:8081", "tcp:8081"]))
        // The emulator gets the shared list only.
        #expect(calls.contains(["-s", "emulator-5554", "reverse", "tcp:8081", "tcp:8081"]))
        #expect(!calls.contains { $0[1] == "emulator-5554" && $0.contains("tcp:3000") })

        let row = try #require(await manager.snapshot().devices.first { $0.id == "USB123" })
        #expect(row.portReverses.first { $0.devicePort == 8081 }?.active == true)
        #expect(row.portReverses.first { $0.devicePort == 3000 }?.source == .device)
    }

    @Test func `dump mode reads reverses but never applies them`() async throws {
        let dir = try TempDir()
        let runner = baseRunner()
        var config = Config()
        config.portReverses = [8081]
        let manager = try makeManager(dir, runner: runner, config: config, allowsChanges: false)
        await manager.refresh()
        #expect(reverseCalls(runner).isEmpty)
        #expect(runner.calls.withLock { $0 }.contains(["-s", "emulator-5554", "reverse", "--list"]))
    }

    @Test func `Virtual Devices are listed and running emulators are matched by AVD name`() async throws {
        let dir = try TempDir()
        let manager = try makeManager(dir, runner: baseRunner(), config: Config(), allowsChanges: false)
        await manager.refresh()
        await manager.refreshVirtualDevices()
        let snapshot = await manager.snapshot()
        #expect(snapshot.emulators.map(\.name) == ["Medium_Phone", "Tablet_API_35"])
        #expect(snapshot.emulators[0].status == .running)
        #expect(snapshot.emulators[0].adbSerial == "emulator-5554")
        #expect(snapshot.emulators[1].status == .stopped)
        #expect(snapshot.simulatorsAvailable == true)
        #expect(snapshot.simulators.count == 4)
        // The emulator is not a Device row.
        #expect(!snapshot.devices.contains { $0.adbSerial == "emulator-5554" })
        let json = try snapshot.dumpJSON()
        #expect(json.contains("\"emulators\""))
        #expect(json.contains("\"simulators\""))
        #expect(json.contains("\"customCommands\""))
    }

    @Test func `a stopped emulator that adb still lists as offline shows as stopped`() async throws {
        let dir = try TempDir()
        let runner = baseRunner()
        let manager = try makeManager(dir, runner: runner, config: Config(), allowsChanges: false)
        await manager.refresh()
        await manager.refreshEmulatorList()
        #expect(await manager.snapshot().emulators.first?.status == .running)
        runner.set("devices -l", "List of devices attached\nemulator-5554 offline transport_id:1\n")
        runner.set("emulator-5554 emu", "error: could not connect to TCP port 5554: Connection refused")
        await manager.refresh()
        #expect(await manager.snapshot().emulators.first?.status == .stopped)
    }

    @Test func `simctl failing means no Xcode`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner(["devices -l": "List of devices attached\n"])
        let manager = try makeManager(dir, runner: runner, config: Config(), allowsChanges: false)
        await manager.refreshVirtualDevices()
        let snapshot = await manager.snapshot()
        #expect(snapshot.simulatorsAvailable == false)
        #expect(snapshot.simulators.isEmpty)
    }

    @Test func `custom commands run with placeholders filled in`() async throws {
        let dir = try TempDir()
        let runner = baseRunner()
        var config = Config()
        config.devices = [DeviceConfig(serial: "USB123", nickname: "Desk Phone")]
        config.customCommands = [
            CustomCommand(name: "Sim", command: "echo {udid}", target: .simulators),
            CustomCommand(name: "Logcat", command: "adb -s {serial} logcat {name}", target: .devices),
        ]
        let manager = try makeManager(dir, runner: runner, config: config)
        await manager.refresh()
        let outcome = await manager.runCustomCommand(index: 1, subject: .device("USB123"))
        #expect(outcome?.succeeded == true)
        #expect(runner.calls.withLock { $0 }.contains(["-lc", "adb -s 'USB123' logcat 'Desk Phone'"]))
        // A command whose target does not match is not run.
        #expect(await manager.runCustomCommand(index: 0, subject: .device("USB123")) == nil)
    }

    @Test func `a successful pair saves the IP and connects through the usual path`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner([
            "devices -l": "List of devices attached\n",
            "pair 203.0.113.5:37000 123456": "Successfully paired to 203.0.113.5:37000 [guid=adb-X-y]",
        ])
        let manager = try makeManager(dir, runner: runner, config: Config())
        let result = await manager.pair(PairRequest(ip: "203.0.113.5", port: 37000, code: "123456"), deviceID: nil)
        #expect(result.outcome == .paired(guid: "adb-X-y"))
        #expect(!result.connected) // TEST-NET: nothing answers
        guard case let .loaded(saved) = dir.configFile.read() else { Issue.record("no config"); return }
        #expect(saved.devices.map(\.lastIP) == ["203.0.113.5"])
    }

    @Test func `a failed pair changes nothing`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner(["pair 203.0.113.5:37000 123456": "Failed: Wrong password or connection was dropped."])
        let manager = try makeManager(dir, runner: runner, config: Config())
        let result = await manager.pair(PairRequest(ip: "203.0.113.5", port: 37000, code: "123456"), deviceID: nil)
        #expect(result.outcome == .wrongCode)
        guard case let .loaded(saved) = dir.configFile.read() else { Issue.record("no config"); return }
        #expect(saved.devices.isEmpty)
    }
}

struct Stage2MenuTests {
    func snapshot(emulator: Bool = true, simulators: Bool? = true) -> Snapshot {
        var s = Snapshot(configPath: "/tmp/c.json", configProblem: nil,
                         tools: [ToolStatus(tool: .adb, path: "/x/adb", installHint: ""),
                                 ToolStatus(tool: .scrcpy, path: "/x/scrcpy", installHint: ""),
                                 ToolStatus(tool: .emulator, path: emulator ? "/x/emulator" : nil, installHint: Tool.emulator.installHint)],
                         devices: [], profiles: [ProfileSummary(name: "Everyday")], activity: nil, message: nil)
        s.emulators = [EmulatorRow(name: "Medium_Phone", status: .running, adbSerial: "emulator-5554")]
        s.simulatorsAvailable = simulators
        if simulators == true { s.simulators = SimctlParser.parse(SimctlTests.fixture) ?? [] }
        return s
    }

    func titles(_ entries: [MenuEntry]) -> [String] {
        entries.compactMap { if case let .item(i) = $0 { i.title } else { nil } }
    }

    func item(_ entries: [MenuEntry], _ title: String) -> MenuItemModel? {
        for case let .item(i) in entries where i.title == title { return i }
        // Rows are grouped behind others ("Mirroring Options", "Connection"): look inside too.
        for case let .item(i) in entries {
            if let found = i.children.flatMap({ item($0, title) }) { return found }
        }
        return nil
    }

    func device(_ status: DeviceStatus) -> DeviceRow {
        DeviceRow(id: "S", name: "Phone", serial: "S", kind: .phone, kindOverridden: false, status: status, route: .usb,
                  adbSerial: "S", address: "10.0.0.2", isRemembered: true, isPending: false, autoConnect: true,
                  pinnedPort: false, defaultProfile: "Everyday", overrides: MirrorOverrides(), lastUsed: nil, mirroringPID: nil)
    }

    @Test func `the Virtual Devices section follows the spec layout`() throws {
        let entries = MenuBuilder.build(snapshot())
        let header = try #require(entries.firstIndex(of: .header("Virtual Devices")))
        #expect(titles(Array(entries[header...])).prefix(5) == ["Medium_Phone", "iPhone Air", "iPad Pro 11-inch (M5)",
                                                                 "iPhone 18 Pro", "More Simulators"])
        let emulator = try #require(item(entries, "Medium_Phone"))
        #expect(emulator.detail == "Running")
        #expect(emulator.icon == MenuIcon("smartphone", .green))
        let actions = titles(emulator.children ?? [])
        // Start and Stop share one row; a running emulator shows Stop.
        #expect(!actions.contains("Start") && actions.contains("Cold Boot") && actions.contains("Stop") && actions.contains("Wipe Data…"))
        #expect(!actions.contains("Pair…") && !actions.contains("Pinned Port"))
        #expect(item(emulator.children ?? [], "Cold Boot")?.enabled == false)
        #expect(item(emulator.children ?? [], "Stop")?.enabled == true)

        let more = try #require(item(entries, "More Simulators"))
        #expect(more.children?.first == .header("iOS 26.0"))
        #expect(titles(more.children ?? []) == ["iPhone 16"])
        #expect(item(entries, "iPad Pro 11-inch (M5)")?.icon?.symbol == "ipad")
        let booted = try #require(item(entries, "iPhone Air"))
        #expect(booted.detail == "Booted")
        #expect(titles(booted.children ?? []).contains("Copy UDID"))
        #expect(item(booted.children ?? [], "Erase…")?.enabled == false)
        #expect(item(booted.children ?? [], "Shut Down")?.action == .simulator("A-2", .shutDown))
    }

    @Test func `missing emulator or Xcode becomes one hint row each`() {
        let entries = MenuBuilder.build(snapshot(emulator: false, simulators: false))
        let t = titles(entries)
        #expect(item(entries, "Android emulator is missing")?.subtitle == Tool.emulator.installHint)
        #expect(t.contains { $0.hasPrefix("iOS simulators need Xcode") })
        #expect(!t.contains("Medium_Phone"))
        // Before simctl has answered, nothing is said about simulators.
        #expect(!titles(MenuBuilder.build(snapshot(simulators: nil))).contains { $0.contains("Xcode") })
    }

    @Test func `Custom Commands appear only where targets match`() throws {
        var s = snapshot()
        s.devices = [device(.connected)]
        #expect(item(MenuBuilder.deviceSubmenu(s.devices[0], snapshot: s), "Custom Commands") == nil)
        s.customCommands = [CustomCommand(name: "Logcat", command: "x", target: .devices),
                            CustomCommand(name: "Screenshot", command: "x", target: .simulators)]
        let commands = try #require(item(MenuBuilder.deviceSubmenu(s.devices[0], snapshot: s), "Custom Commands"))
        #expect(titles(commands.children ?? []) == ["Logcat"])
        #expect(item(commands.children ?? [], "Logcat")?.action == .runCustomCommand(index: 0, .device("S")))
        let entries = MenuBuilder.build(s)
        #expect(item(item(entries, "Medium_Phone")?.children ?? [], "Custom Commands") == nil)
        let sim = try #require(item(item(entries, "iPhone Air")?.children ?? [], "Custom Commands"))
        #expect(sim.children?.count == 1)
    }

    @Test func `Pair is offered when not Connected, and the shape stays put`() {
        let s = snapshot()
        let off = MenuBuilder.deviceSubmenu(device(.notPaired), snapshot: s)
        let on = MenuBuilder.deviceSubmenu(device(.connected), snapshot: s)
        #expect(item(off, "Pair…")?.enabled == true)
        #expect(item(off, "Pair…")?.action == .pair("S"))
        #expect(item(on, "Pair…")?.enabled == false)
        #expect(MenuEntry.sameShape(off, on))
    }

    @Test func `Port Reverses submenu: own entries are removable, shared are not`() throws {
        var d = device(.connected)
        d.portReverses = PortReverses.rows(shared: [8081], own: [3000], active: [ReverseRule(devicePort: 8081, hostPort: 8081)])
        let reverses = try #require(item(MenuBuilder.deviceSubmenu(d, snapshot: snapshot()), "Port Reverses"))
        let rows = reverses.children ?? []
        #expect(item(rows, "tcp:8081")?.checked == true)
        #expect(item(rows, "tcp:8081")?.action == nil)
        #expect(item(rows, "tcp:3000")?.checked == false)
        #expect(item(rows, "tcp:3000")?.action == .removePortReverse("S", port: 3000))
        #expect(item(rows, "Add Port…")?.action == .addPortReverse("S"))
        #expect(reverses.detail == "1")
    }

    @Test func `the shared list is edited in Settings, not in the menu`() {
        var s = snapshot()
        s.sharedPortReverses = [8081]
        #expect(item(MenuBuilder.build(s), "Shared Port Reverses") == nil)
    }

    @Test func `an emulator starting keeps the menu shape`() {
        var a = snapshot()
        a.emulators[0].status = .stopped
        var b = a
        b.emulators[0].status = .starting
        #expect(MenuEntry.sameShape(MenuBuilder.build(a), MenuBuilder.build(b)))
        #expect(MenuBuilder.build(a) != MenuBuilder.build(b))
    }
}
