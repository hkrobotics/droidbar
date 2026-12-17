import Foundation
import os
import Testing
@testable import DroidbarCore

/// Answers adb commands from fixtures and records every call.
final class FakeRunner: CommandRunning {
    let responses: OSAllocatedUnfairLock<[String: String]>
    let calls = OSAllocatedUnfairLock<[[String]]>(initialState: [])

    init(_ responses: [String: String]) {
        self.responses = OSAllocatedUnfairLock(initialState: responses)
    }

    func set(_ key: String, _ value: String) { responses.withLock { $0[key] = value } }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> ProcessResult {
        calls.withLock { $0.append(arguments) }
        let key = arguments.first == "-s" && arguments.count > 2 ? "\(arguments[1]) \(arguments[2])" : arguments.joined(separator: " ")
        return ProcessResult(exitCode: 0, stdout: responses.withLock { $0[key] } ?? "")
    }
}

struct DeviceManagerTests {
    static func identify(serial: String, model: String, tv: Bool = false, wifi: String? = nil) -> String {
        """
        [ro.serialno]: [\(serial)]
        [ro.product.model]: [\(model)]
        [ro.build.characteristics]: [\(tv ? "tv" : "default")]
        __droidbar__
        \(tv ? "true" : "false")
        __droidbar__
        \(wifi.map { "3: wlan0 inet \($0)/24 brd x" } ?? "")
        """
    }

    func makeManager(_ dir: borrowing TempDir, runner: FakeRunner, config: Config, allowsChanges: Bool = true) throws -> DeviceManager {
        var config = config
        config.tools = ToolPaths(adb: "/fake/adb", scrcpy: "/fake/scrcpy")
        try dir.configFile.write(config)
        let env = DeviceManager.Environment(
            runner: runner,
            resolver: ToolResolver(environment: [:], homeDirectory: "/nonexistent", isExecutable: { $0.hasPrefix("/fake/") }),
            allowsChanges: allowsChanges
        )
        return DeviceManager(configFile: dir.configFile, environment: env)
    }

    @Test func `no devices gives an empty, valid snapshot`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner(["devices -l": "List of devices attached\n\n"])
        let manager = try makeManager(dir, runner: runner, config: Config())
        await manager.refresh()
        let snapshot = await manager.snapshot()
        #expect(snapshot.devices.isEmpty)
        #expect(snapshot.has(.adb))
        #expect(!snapshot.anyConnected)
        #expect(try snapshot.dumpJSON().contains("\"devices\" : ["))
    }

    @Test func `refresh identifies, merges a Pending Device and drops the worse connection`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner([
            "devices -l": """
            List of devices attached
            10.0.0.7:5555          device product:p model:TV_Box device:d transport_id:1
            adb-TVSERIAL-xyz._adb-tls-connect._tcp device product:p model:TV_Box device:d transport_id:2
            USB123                 device usb:1-1 product:q model:Phone device:e transport_id:3

            """,
            "10.0.0.7:5555 shell": Self.identify(serial: "TVSERIAL", model: "TV Box", tv: true),
            "adb-TVSERIAL-xyz._adb-tls-connect._tcp shell": Self.identify(serial: "TVSERIAL", model: "TV Box", tv: true),
            "USB123 shell": Self.identify(serial: "USB123", model: "Phone", wifi: "10.0.0.8"),
        ])
        var config = Config()
        config.addPendingDevice(ip: "10.0.0.7")
        config.devices[0].nickname = "Den"
        let manager = try makeManager(dir, runner: runner, config: config)
        await manager.refresh()

        let calls = runner.calls.withLock { $0 }
        #expect(calls.contains(["disconnect", "adb-TVSERIAL-xyz._adb-tls-connect._tcp"]))
        #expect(!calls.contains { $0.first == "disconnect" && $0.last == "10.0.0.7:5555" })

        guard case let .loaded(saved) = dir.configFile.read() else { Issue.record("config not saved"); return }
        #expect(saved.devices.count == 2)
        let tv = try #require(saved.devices.first { $0.serial == "TVSERIAL" })
        #expect(tv.nickname == "Den")
        #expect(tv.lastIP == "10.0.0.7")
        #expect(tv.detectedKind == .tv)
        let phone = try #require(saved.devices.first { $0.serial == "USB123" })
        #expect(phone.lastIP == "10.0.0.8")

        let snapshot = await manager.snapshot()
        let tvRow = try #require(snapshot.devices.first { $0.id == "TVSERIAL" })
        #expect(tvRow.status == .connected)
        #expect(tvRow.route == .pinnedPort)
        #expect(tvRow.kind == .tv)
        #expect(tvRow.defaultProfile == "TV")
        let phoneRow = try #require(snapshot.devices.first { $0.id == "USB123" })
        #expect(phoneRow.route == .usb)
        #expect(phoneRow.defaultProfile == "Everyday")
    }

    @Test func `dump mode never changes anything`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner([
            "devices -l": """
            List of devices attached
            10.0.0.7:5555          device transport_id:1
            10.0.0.7:41000         device transport_id:2
            0123456789ABCDEF       unauthorized usb:1-2 transport_id:11

            """,
            "10.0.0.7:5555 shell": Self.identify(serial: "S", model: "M"),
            "10.0.0.7:41000 shell": Self.identify(serial: "S", model: "M"),
        ])
        let manager = try makeManager(dir, runner: runner, config: Config(), allowsChanges: false)
        let before = try Data(contentsOf: dir.configFile.url)
        await manager.refresh()
        await manager.connect("anything")
        #expect(try Data(contentsOf: dir.configFile.url) == before)
        #expect(!runner.calls.withLock { $0 }.contains { $0.first == "disconnect" || $0.first == "connect" })

        let rows = await manager.snapshot().devices
        #expect(rows.count == 2)
        let identified = try #require(rows.first { $0.serial == "S" })
        #expect(!identified.isRemembered)
        #expect(identified.route == .pinnedPort)
        #expect(rows.contains { $0.status == .unauthorized && $0.route == .usb })
    }

    @Test func `observers only hear about changes`() async throws {
        let dir = try TempDir()
        let runner = FakeRunner(["devices -l": "List of devices attached\n"])
        let manager = try makeManager(dir, runner: runner, config: Config())
        let count = OSAllocatedUnfairLock(initialState: 0)
        await manager.setObserver { _ in count.withLock { $0 += 1 } }
        await manager.refresh()
        await manager.refresh()
        #expect(count.withLock { $0 } == 1)
        await manager.toggleAudio("missing")
        #expect(count.withLock { $0 } == 1)
        await manager.addDevice(ip: "203.0.113.1") // TEST-NET: unreachable, so the connect fails fast
        #expect(count.withLock { $0 } > 1)
    }
}

struct MenuBuilderTests {
    func snapshot(devices: [DeviceRow] = [], adb: String? = "/x/adb", scrcpy: String? = "/x/scrcpy") -> Snapshot {
        Snapshot(configPath: "/tmp/c.json", configProblem: nil,
                 tools: [ToolStatus(tool: .adb, path: adb, installHint: Tool.adb.installHint),
                         ToolStatus(tool: .scrcpy, path: scrcpy, installHint: Tool.scrcpy.installHint)],
                 devices: devices, profiles: Profile.defaults.map(ProfileSummary.init), activity: nil, message: nil)
    }

    func titles(_ entries: [MenuEntry]) -> [String] {
        entries.compactMap { if case let .item(i) = $0 { i.title } else { nil } }
    }

    func row(_ id: String, status: DeviceStatus) -> DeviceRow {
        DeviceRow(id: id, name: id, serial: id, kind: .phone, kindOverridden: false, status: status, route: nil,
                  adbSerial: nil, address: "10.0.0.2", isRemembered: true, isPending: false, autoConnect: true,
                  pinnedPort: false, defaultProfile: "Everyday", overrides: MirrorOverrides(), lastUsed: nil, mirroringPID: nil)
    }

    @Test func `zero devices still offers adding one`() {
        let entries = MenuBuilder.build(snapshot())
        let t = titles(entries)
        #expect(t.contains("No devices yet"))
        #expect(t.contains("Add Device…"))
        #expect(t.contains("Scan Network"))
        #expect(entries.first == .header("Devices"))
        #expect(t.last == "Quit Droidbar")
    }

    @Test func `a missing tool shows one install row`() {
        let entries = MenuBuilder.build(snapshot(scrcpy: nil))
        guard case let .item(first) = entries[0] else { Issue.record("no warning row"); return }
        #expect(first.subtitle == Tool.scrcpy.installHint)
        #expect(!entries.contains { if case let .item(i) = $0 { i.subtitle == Tool.adb.installHint } else { false } })
    }

    @Test func `a status change keeps the shape, a new device does not`() {
        let a = MenuBuilder.build(snapshot(devices: [row("A", status: .notConnected)]))
        let b = MenuBuilder.build(snapshot(devices: [row("A", status: .connected)]))
        let c = MenuBuilder.build(snapshot(devices: [row("A", status: .connected), row("B", status: .notConnected)]))
        #expect(a != b)
        #expect(MenuEntry.sameShape(a, b))
        #expect(!MenuEntry.sameShape(b, c))
    }

    @Test func `a Device row shows what it is doing and how it is reached`() {
        var d = row("A", status: .connected)
        d.route = .usb
        #expect(MenuBuilder.statusLine(d) == "Connected · USB")
        #expect(MenuBuilder.deviceIcon(d) == MenuIcon("smartphone", .green, large: true))
        d.status = .mirroring
        d.isRecording = true
        #expect(MenuBuilder.statusLine(d) == "Recording · USB")
        #expect(MenuBuilder.deviceIcon(d).tint == .red)
        d.status = .pending
        d.kind = .tv
        d.address = "10.0.0.2:5555"
        #expect(MenuBuilder.statusLine(d) == "Never connected · 10.0.0.2")
        #expect(MenuBuilder.deviceIcon(d) == MenuIcon("tv", .dim, large: true))
    }

    @Test func `Mirror All turns into Stop All Mirroring once everything mirrors`() {
        func action(_ devices: [DeviceRow]) -> MenuItemModel? {
            for case let .item(i) in MenuBuilder.actionsSection(snapshot(devices: devices)) where i.title.contains("Mirror") { return i }
            return nil
        }
        #expect(action([])?.enabled == false)
        #expect(action([row("A", status: .connected)])?.action == .mirrorAll)
        #expect(action([row("A", status: .mirroring), row("B", status: .connected)])?.action == .mirrorAll)
        #expect(action([row("A", status: .mirroring)])?.action == .stopAllMirroring)
    }

    @Test func `sorting puts connected first, then recently used`() {
        var old = row("Old", status: .notConnected)
        old.lastUsed = Date(timeIntervalSince1970: 10)
        var recent = row("Recent", status: .notConnected)
        recent.lastUsed = Date(timeIntervalSince1970: 20)
        let live = row("Live", status: .mirroring)
        let never = row("Never", status: .pending)
        #expect(Snapshot.sorted([never, old, recent, live]).map(\.id) == ["Live", "Recent", "Old", "Never"])
    }
}
