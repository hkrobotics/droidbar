import Foundation
import Testing
@testable import DroidbarCore

/// A fresh temporary folder per test; the real config path is never touched.
struct TempDir: ~Copyable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("droidbar-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    var configFile: ConfigFile { ConfigFile(url: url.appendingPathComponent("droidbar/config.json")) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

struct ConfigTests {
    @Test func `default Profiles match the spec`() {
        let profiles = Dictionary(uniqueKeysWithValues: Profile.defaults.map { ($0.name, $0.options) })
        #expect(Profile.defaults.map(\.name) == ["Balanced", "Sharp", "Light", "TV", "Screen off", "Record"])
        #expect(profiles["Balanced"] == ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M"])
        #expect(profiles["Sharp"] == ["--max-fps=60", "--video-bit-rate=16M"])
        #expect(profiles["Light"] == ["--max-size=720", "--max-fps=30", "--video-bit-rate=2M"])
        #expect(profiles["TV"] == ["--max-size=480", "--max-fps=15", "--video-bit-rate=2M", "--keyboard=uhid"])
        #expect(profiles["Screen off"] == profiles["Balanced"]! + ["--turn-screen-off", "--stay-awake"])
        #expect(profiles["Record"] == profiles["Balanced"]! + ["--record={recordings}/{name}-{timestamp}.mp4"])
    }

    @Test func `Phones default to Balanced and TVs to TV`() {
        var config = Config()
        let phone = DeviceConfig(serial: "P")
        let tv = DeviceConfig(serial: "T", detectedKind: .tv)
        let overriddenToPhone = DeviceConfig(serial: "O", kind: .phone, detectedKind: .tv)
        let chosen = DeviceConfig(serial: "C", profile: "Sharp")
        let stale = DeviceConfig(serial: "S", profile: "Deleted")
        #expect(config.defaultProfile(for: phone)?.name == "Balanced")
        #expect(config.defaultProfile(for: tv)?.name == "TV")
        #expect(config.defaultProfile(for: overriddenToPhone)?.name == "Balanced")
        #expect(config.defaultProfile(for: chosen)?.name == "Sharp")
        #expect(config.defaultProfile(for: stale)?.name == "Balanced")
        config.profiles = [Profile(name: "Only", options: [])]
        #expect(config.defaultProfile(for: tv)?.name == "Only")
    }

    @Test func `save and load round trip`() throws {
        let dir = try TempDir()
        let file = dir.configFile
        var config = Config()
        config.tools.adb = "/custom/adb"
        config.portReverses = [8081]
        config.customCommands = [CustomCommand(name: "Logcat", command: "adb -s {serial} logcat")]
        config.devices = [
            DeviceConfig(serial: "S1", nickname: "Desk", lastIP: "10.0.0.2", kind: .tv, autoConnect: false,
                         pinnedPort: true, profile: "Light", overrides: MirrorOverrides(maxSize: 720, audio: true),
                         portReverses: [3000], model: "Model", detectedKind: .tv,
                         lastUsed: Date(timeIntervalSince1970: 1_700_000_000)),
            DeviceConfig(lastIP: "10.0.0.3"),
        ]
        try file.write(config)
        #expect(file.read() == .loaded(config))
    }

    @Test func `unknown keys survive a load and save`() throws {
        let dir = try TempDir()
        let file = dir.configFile
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = """
        {"devices":[{"serial":"S1","nickname":"A","futureDeviceKey":{"x":[1,true,null]}}],
         "futureTopLevel":"keep me"}
        """
        try Data(json.utf8).write(to: file.url)
        let manager = ConfigManager(file: file, mode: .readWrite)
        #expect(manager.update { $0.updateDevice("S1") { $0.nickname = "B" } })
        let text = try String(contentsOf: file.url, encoding: .utf8)
        #expect(text.contains("\"futureTopLevel\" : \"keep me\""))
        #expect(text.contains("futureDeviceKey"))
        guard case let .loaded(reloaded) = file.read() else { Issue.record("did not reload"); return }
        #expect(reloaded.devices[0].nickname == "B")
        #expect(reloaded.devices[0].extra["futureDeviceKey"] == .object(["x": .array([.number(1), .bool(true), .null])]))
        #expect(reloaded.profiles == Profile.defaults)
    }

    @Test func `a missing file is created with defaults`() throws {
        let dir = try TempDir()
        let manager = ConfigManager(file: dir.configFile, mode: .createOnly)
        #expect(manager.problem == nil)
        #expect(dir.configFile.read() == .loaded(Config()))
    }

    @Test func `an unparsable file is left untouched and the last good settings are kept`() throws {
        let dir = try TempDir()
        let file = dir.configFile
        let manager = ConfigManager(file: file, mode: .readWrite)
        manager.update { $0.addPendingDevice(ip: "10.0.0.9") }

        let broken = Data("{ \"devices\": [ oops ".utf8)
        try broken.write(to: file.url)
        manager.reload()
        #expect(manager.problem != nil)
        #expect(manager.config.devices.map(\.lastIP) == ["10.0.0.9"])

        let saved = manager.update { $0.addPendingDevice(ip: "10.0.0.10") }
        #expect(!saved)
        #expect(try Data(contentsOf: file.url) == broken)
        #expect(manager.config.devices.count == 2)

        // Fixing the file clears the warning and saves work again.
        try file.write(Config())
        #expect(manager.update { $0.addPendingDevice(ip: "10.0.0.11") })
        #expect(manager.problem == nil)
    }

    @Test func `a device without serial or IP makes the file unparsable`() throws {
        let dir = try TempDir()
        let file = dir.configFile
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"devices":[{"nickname":"x"}]}"#.utf8).write(to: file.url)
        guard case .unparsable = file.read() else { Issue.record("expected unparsable"); return }
    }

    @Test func `createOnly never changes an existing file`() throws {
        let dir = try TempDir()
        let file = dir.configFile
        try file.write(Config())
        let before = try Data(contentsOf: file.url)
        let manager = ConfigManager(file: file, mode: .createOnly)
        #expect(!manager.update { $0.addPendingDevice(ip: "10.0.0.1") })
        #expect(try Data(contentsOf: file.url) == before)
    }

    // MARK: Pending and Known Devices

    @Test func `a Pending Device merges into the Known Device it turns out to be`() {
        var config = Config()
        config.devices = [
            DeviceConfig(serial: "S1", nickname: "", lastIP: "10.0.0.2", pinnedPort: true, profile: "Sharp"),
            DeviceConfig(nickname: "Living room", lastIP: "10.0.0.7"),
        ]
        config.recordConnection(serial: "S1", ip: "10.0.0.7", model: "Model X", detectedKind: .tv)
        #expect(config.devices.count == 1)
        let merged = config.devices[0]
        #expect(merged.serial == "S1")
        #expect(merged.lastIP == "10.0.0.7")
        #expect(merged.nickname == "Living room")
        #expect(merged.pinnedPort)
        #expect(merged.profile == "Sharp")
        #expect(merged.model == "Model X")
        #expect(merged.detectedKind == .tv)
    }

    @Test func `a Known Device keeps its nickname over a Pending one`() {
        var config = Config()
        config.devices = [DeviceConfig(serial: "S1", nickname: "Mine"), DeviceConfig(nickname: "Other", lastIP: "10.0.0.7")]
        config.recordConnection(serial: "S1", ip: "10.0.0.7", model: nil, detectedKind: nil)
        #expect(config.devices.map(\.nickname) == ["Mine"])
    }

    @Test func `a Pending Device becomes Known on first connect`() {
        var config = Config()
        config.addPendingDevice(ip: "10.0.0.7")
        #expect(config.devices[0].isPending)
        #expect(config.devices[0].id == "pending:10.0.0.7")
        config.recordConnection(serial: "NEW", ip: "10.0.0.7", model: "Phone", detectedKind: .phone)
        #expect(config.devices.count == 1)
        #expect(config.devices[0].serial == "NEW")
        #expect(config.devices[0].displayName == "Phone")
        #expect(!config.devices[0].isPending)
    }

    @Test func `an unseen Device is remembered`() {
        var config = Config()
        config.recordConnection(serial: "USB1", ip: nil, model: "Pixel", detectedKind: .phone)
        #expect(config.devices == [DeviceConfig(serial: "USB1", model: "Pixel", detectedKind: .phone)])
    }

    @Test func `adding the same IP twice keeps one entry`() {
        var config = Config()
        let first = config.addPendingDevice(ip: "10.0.0.7")
        let second = config.addPendingDevice(ip: "10.0.0.7")
        #expect(first == second)
        #expect(config.devices.count == 1)
    }

    @Test func `Forget removes the Device`() {
        var config = Config()
        config.devices = [DeviceConfig(serial: "A"), DeviceConfig(serial: "B")]
        config.forget("A")
        #expect(config.devices.map(\.serial) == ["B"])
    }
}
