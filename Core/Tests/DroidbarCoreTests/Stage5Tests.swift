import Foundation
import os
import Testing
@testable import DroidbarCore

// MARK: Profiles by purpose

struct PurposeProfileTests {
    @Test func `default Profiles match the spec, each with a description and icon`() {
        let byName = Dictionary(uniqueKeysWithValues: Profile.defaults.map { ($0.name, $0) })
        #expect(Profile.defaults.map(\.name) == ["Everyday", "Crisp", "Weak Wi-Fi", "Desk", "Present", "Gaming", "Watch",
                                                 "Camera", "Listen", "TV"])
        let everyday = ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M", "--no-audio", "--always-on-top"]
        #expect(byName["Everyday"]?.options == everyday)
        #expect(byName["Crisp"]?.options == ["--video-codec=h265", "--max-fps=60", "--video-bit-rate=16M", "--no-audio", "--always-on-top"])
        #expect(byName["Weak Wi-Fi"]?.options == ["--max-size=720", "--max-fps=30", "--video-bit-rate=2M", "--video-buffer=50",
                                                  "--no-audio", "--always-on-top"])
        #expect(byName["Desk"]?.options == everyday + ["--turn-screen-off", "--stay-awake", "--power-off-on-close"])
        #expect(byName["Present"]?.options == ["--max-fps=60", "--video-bit-rate=12M", "--show-touches", "--no-control", "--stay-awake"])
        #expect(byName["Gaming"]?.options == ["--max-size=1080", "--max-fps=60", "--video-bit-rate=12M", "--video-buffer=0",
                                              "--keyboard=uhid", "--mouse=uhid", "--gamepad=uhid"])
        #expect(byName["Watch"]?.options == ["--max-size=1080", "--max-fps=60", "--video-bit-rate=12M", "--fullscreen"])
        #expect(byName["Camera"]?.options == ["--video-source=camera", "--camera-facing=back", "--camera-size=1920x1080",
                                              "--no-audio", "--always-on-top"])
        #expect(byName["Listen"]?.options == ["--no-video", "--audio-source=playback", "--audio-dup"])
        #expect(byName["TV"]?.options == ["--max-size=480", "--max-fps=15", "--video-bit-rate=2M", "--keyboard=uhid",
                                          "--no-audio", "--always-on-top"])
        let icons = Profile.defaults.map { $0.icon ?? "" }
        #expect(icons == ["rectangle.on.rectangle", "text.magnifyingglass", "wifi.exclamationmark", "moon", "hand.tap",
                          "gamecontroller", "play.rectangle", "camera", "headphones", "tv"])
        #expect(Profile.defaults.allSatisfy { !($0.description ?? "").isEmpty })
        #expect(!Profile.defaults.contains { $0.name == "Record" })
    }

    @Test func `description and icon round-trip and are optional in the file`() throws {
        let decoded = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Old","options":["--max-fps=30"]}"#.utf8))
        #expect(decoded == Profile(name: "Old", options: ["--max-fps=30"]))
        let full = Profile(name: "N", options: ["--x"], description: "What for", icon: "star")
        #expect(try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test func `the menu lists Profiles with icon and description`() {
        var row = Stage2MenuTests().device(.connected)
        row.defaultProfile = "Crisp"
        var snapshot = Stage2MenuTests().snapshot()
        snapshot.profiles = Profile.defaults.map(ProfileSummary.init)
        let submenu = MenuBuilder.deviceSubmenu(row, snapshot: snapshot)
        for title in ["Mirror With", "Default Profile"] {
            let item = try? #require(Stage2MenuTests().item(submenu, title))
            let crisp = item?.children.flatMap { Stage2MenuTests().item($0, "Crisp") }
            #expect(crisp?.icon == MenuIcon("text.magnifyingglass"))
            #expect(crisp?.subtitle == Profile.defaults[1].description)
            #expect(crisp?.checked == true)
        }
    }

    @Test func `Listen opens no window, so Stop has to end it differently`() {
        #expect(ScrcpyArguments.isWindowless(Profile.defaults.first { $0.name == "Listen" }!.options))
        #expect(!ScrcpyArguments.isWindowless(Profile.defaults.first { $0.name == "Camera" }!.options))
        #expect(ScrcpyArguments.isWindowless(["--no-window", "--record=x.mp4"]))
    }

    @Test func `a recording falls back to a Profile that shows the screen`() {
        #expect(Profile.defaults.first { $0.name == "Everyday" }!.showsScreen)
        #expect(!Profile.defaults.first { $0.name == "Listen" }!.showsScreen)
        #expect(!Profile.defaults.first { $0.name == "Camera" }!.showsScreen)
    }
}

// MARK: Migration

struct MigrationTests {
    /// A config as version 0.1.3 wrote it, with one default Profile edited, one user-made, and
    /// Devices using old names and overrides.
    static let oldConfig = """
    {
      "customCommands" : [

      ],
      "devices" : [
        {
          "autoConnect" : true,
          "detectedKind" : "phone",
          "lastIP" : "10.0.0.2",
          "model" : "Phone A",
          "nickname" : "Desk Phone",
          "overrides" : {
            "alwaysOnTop" : true,
            "audio" : false,
            "screenOff" : false,
            "stayAwake" : false
          },
          "pinnedPort" : false,
          "portReverses" : [

          ],
          "profile" : "Sharp",
          "serial" : "SERIAL-A"
        },
        {
          "autoConnect" : true,
          "lastIP" : "10.0.0.3",
          "nickname" : "",
          "overrides" : {
            "alwaysOnTop" : false,
            "audio" : true,
            "maxSize" : 720,
            "screenOff" : true,
            "stayAwake" : false
          },
          "pinnedPort" : true,
          "portReverses" : [
            8081
          ],
          "profile" : "Balanced",
          "serial" : "SERIAL-B"
        },
        {
          "autoConnect" : true,
          "lastIP" : "10.0.0.4",
          "nickname" : "",
          "overrides" : {
            "alwaysOnTop" : true,
            "audio" : false,
            "screenOff" : false,
            "stayAwake" : false
          },
          "pinnedPort" : false,
          "portReverses" : [

          ],
          "profile" : "Record",
          "serial" : "SERIAL-C"
        },
        {
          "autoConnect" : true,
          "lastIP" : "10.0.0.5",
          "nickname" : "",
          "overrides" : {
            "alwaysOnTop" : true,
            "audio" : false,
            "screenOff" : false,
            "stayAwake" : false
          },
          "pinnedPort" : false,
          "portReverses" : [

          ],
          "profile" : "Screen off",
          "serial" : "SERIAL-D"
        }
      ],
      "portReverses" : [

      ],
      "profiles" : [
        {
          "name" : "Balanced",
          "options" : [
            "--max-size=1080",
            "--max-fps=60",
            "--video-bit-rate=8M"
          ]
        },
        {
          "name" : "Sharp",
          "options" : [
            "--max-fps=60",
            "--video-bit-rate=16M"
          ]
        },
        {
          "name" : "Light",
          "options" : [
            "--max-size=720",
            "--max-fps=30",
            "--video-bit-rate=4M"
          ]
        },
        {
          "name" : "TV",
          "options" : [
            "--max-size=480",
            "--max-fps=15",
            "--video-bit-rate=2M",
            "--keyboard=uhid"
          ]
        },
        {
          "name" : "Screen off",
          "options" : [
            "--max-size=1080",
            "--max-fps=60",
            "--video-bit-rate=8M",
            "--turn-screen-off",
            "--stay-awake"
          ]
        },
        {
          "name" : "Record",
          "options" : [
            "--max-size=1080",
            "--max-fps=60",
            "--video-bit-rate=8M",
            "--record={recordings}/{name}-{timestamp}.mp4"
          ]
        },
        {
          "name" : "Gaming",
          "options" : [
            "--max-fps=120"
          ]
        },
        {
          "name" : "Kiosk",
          "options" : [
            "--no-control"
          ]
        }
      ],
      "recordingsFolder" : "~/Movies/Droidbar",
      "tools" : {

      }
    }
    """

    func writeOld(_ dir: borrowing TempDir) throws -> ConfigFile {
        let file = dir.configFile
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Self.oldConfig.utf8).write(to: file.url)
        return file
    }

    @Test func `old defaults are replaced, edited and user-made Profiles kept`() throws {
        let dir = try TempDir()
        let manager = ConfigManager(file: try writeOld(dir), mode: .readWrite)
        let config = manager.config
        #expect(manager.problem == nil)
        #expect(config.configVersion == 2)
        let names = config.profiles.map(\.name)
        // New defaults first, except Gaming, which the user already has; then the kept ones.
        #expect(names == ["Everyday", "Crisp", "Weak Wi-Fi", "Desk", "Present", "Watch", "Camera", "Listen", "TV",
                          "Light", "Gaming", "Kiosk"])
        #expect(config.profile(named: "Light")?.options == ["--max-size=720", "--max-fps=30", "--video-bit-rate=4M"])
        #expect(config.profile(named: "Gaming")?.options == ["--max-fps=120"])
        #expect(config.profile(named: "TV") == Profile.defaults.last)
        #expect(config.profile(named: "Record") == nil)
        #expect(config.profile(named: "Balanced") == nil)
    }

    @Test func `Device default names follow, and old-default overrides become unset`() throws {
        let dir = try TempDir()
        let config = ConfigManager(file: try writeOld(dir), mode: .readWrite).config
        #expect(config.device("SERIAL-A")?.profile == "Crisp")
        #expect(config.device("SERIAL-B")?.profile == "Everyday")
        #expect(config.device("SERIAL-C")?.profile == nil)
        #expect(config.device("SERIAL-D")?.profile == "Desk")
        #expect(config.device("SERIAL-A")?.overrides == MirrorOverrides())
        // Values that differ from the old defaults stay as overrides.
        #expect(config.device("SERIAL-B")?.overrides == MirrorOverrides(maxSize: 720, audio: true, alwaysOnTop: false, screenOff: true))
        #expect(config.device("SERIAL-B")?.pinnedPort == true)
        #expect(config.device("SERIAL-B")?.portReverses == [8081])
        #expect(config.defaultProfile(for: config.device("SERIAL-C")!)?.name == "Everyday")
    }

    @Test func `migration is saved once, with configVersion, and a second load changes nothing`() throws {
        let dir = try TempDir()
        let file = try writeOld(dir)
        let first = ConfigManager(file: file, mode: .readWrite).config
        let saved = try String(contentsOf: file.url, encoding: .utf8)
        #expect(saved.contains("\"configVersion\" : 2"))
        let second = ConfigManager(file: file, mode: .readWrite).config
        #expect(second == first)
        #expect(try String(contentsOf: file.url, encoding: .utf8) == saved)
        // Running it again on a migrated config is a no-op too.
        #expect(first.migrated() == first)
    }

    @Test func `a migrated config where the user later edits names is left alone`() {
        var config = Config()
        config.profiles.append(Profile(name: "Balanced", options: ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M"]))
        #expect(config.migrated() == config)
    }

    @Test func `dump-state migrates in memory only`() throws {
        let dir = try TempDir()
        let file = try writeOld(dir)
        let manager = ConfigManager(file: file, mode: .createOnly)
        #expect(manager.config.configVersion == 2)
        #expect(try String(contentsOf: file.url, encoding: .utf8) == Self.oldConfig)
    }

    @Test func `a new config is written at the current version`() throws {
        let dir = try TempDir()
        _ = ConfigManager(file: dir.configFile, mode: .readWrite)
        guard case let .loaded(config) = dir.configFile.read() else { Issue.record("not written"); return }
        #expect(config.configVersion == Config.currentVersion)
        #expect(config.profiles == Profile.defaults)
    }
}

// MARK: Three-state overrides

struct OverrideTests {
    let everyday = Profile.defaults[0]
    let watch = Profile.defaults.first { $0.name == "Watch" }!

    @Test func `old configs decode booleans as set overrides; unset ones are not written`() throws {
        let old = try JSONDecoder().decode(MirrorOverrides.self, from: Data(#"{"audio":true,"alwaysOnTop":false,"screenOff":false,"stayAwake":true}"#.utf8))
        #expect(old == MirrorOverrides(audio: true, alwaysOnTop: false, screenOff: false, stayAwake: true))
        let empty = try JSONDecoder().decode(MirrorOverrides.self, from: Data("{}".utf8))
        #expect(empty == MirrorOverrides())
        #expect(String(decoding: try JSONEncoder().encode(MirrorOverrides()), as: UTF8.self) == "{}")
    }

    @Test func `effective values come from the Profile unless overridden`() {
        #expect(MirrorOverrides().effective(for: everyday) == EffectiveSwitches(audio: false, alwaysOnTop: true, screenOff: false, stayAwake: false))
        #expect(MirrorOverrides().effective(for: watch) == EffectiveSwitches(audio: true, alwaysOnTop: false, screenOff: false, stayAwake: false))
        let desk = Profile.defaults.first { $0.name == "Desk" }!
        #expect(MirrorOverrides(stayAwake: false).effective(for: desk) == EffectiveSwitches(audio: false, alwaysOnTop: true, screenOff: true, stayAwake: false))
        #expect(MirrorOverrides(audio: true).effective(for: everyday).audio)
    }

    @Test func `a click sets the opposite of the effective value, or unsets it`() {
        var o = MirrorOverrides()
        o.toggle(.audio, profile: everyday)
        #expect(o.audio == true)
        o.toggle(.audio, profile: everyday)
        #expect(o.audio == nil) // Back to what the Profile says.
        o.toggle(.alwaysOnTop, profile: watch)
        #expect(o.alwaysOnTop == true)
        o.toggle(.alwaysOnTop, profile: everyday)
        #expect(o.alwaysOnTop == false)
    }

    @Test func `the menu checks the effective values`() throws {
        var row = Stage2MenuTests().device(.connected)
        row.overrides = MirrorOverrides(audio: true)
        row.effective = row.overrides.effective(for: everyday)
        let submenu = MenuBuilder.deviceSubmenu(row, snapshot: Stage2MenuTests().snapshot())
        let audio = try #require(Stage2MenuTests().item(submenu, "Audio"))
        let top = try #require(Stage2MenuTests().item(submenu, "Always on Top"))
        #expect(audio.checked)
        #expect(audio.subtitle == "Changed for this Device")
        #expect(top.checked)
        #expect(top.subtitle == nil)
    }

    @Test func `the manager toggles against the default Profile`() async throws {
        let dir = try TempDir()
        let config = Config(devices: [DeviceConfig(serial: "P", profile: "Watch")])
        let manager = try Stage2ManagerTests().makeManager(dir, runner: Stage2ManagerTests().baseRunner(), config: config)
        await manager.toggleAudio("P")
        await manager.toggleAlwaysOnTop("P")
        guard case let .loaded(saved) = dir.configFile.read() else { Issue.record("not saved"); return }
        #expect(saved.device("P")?.overrides == MirrorOverrides(audio: false, alwaysOnTop: true))
    }
}

// MARK: Settings Profile editor

struct ProfileControlsTests {
    @Test(arguments: Profile.defaults)
    func `every default Profile round-trips through the controls`(profile: Profile) {
        let controls = ProfileControls(options: profile.options)
        #expect(Set(controls.options) == Set(profile.options))
        #expect(controls.options.count == profile.options.count)
        #expect(ProfileControls(options: controls.options) == controls)
    }

    @Test func `controls read the common options`() {
        let c = ProfileControls(options: Profile.defaults.first { $0.name == "Crisp" }!.options)
        #expect(c.codec == "h265")
        #expect(c.maxFPS == 60)
        #expect(c.bitRate == "16M")
        #expect(!c.audio)
        #expect(c.alwaysOnTop)
        #expect(c.source == .screen)
        #expect(c.extra.isEmpty)
        let listen = ProfileControls(options: ["--no-video", "--audio-source=playback", "--audio-dup"])
        #expect(listen.source == .audioOnly)
        #expect(listen.extra == ["--audio-source=playback", "--audio-dup"])
        let front = ProfileControls(options: ["--video-source=camera", "--camera-facing=front"])
        #expect(front.source == .frontCamera)
        #expect(front.extra.isEmpty)
    }

    @Test func `unknown options are kept in Extra options, in order`() {
        let options = ["-m1024", "--max-size=1080", "--crop=1224:1440:0:0", "--window-title=My Phone", "--video-codec=vp8",
                       "--video-source=camera", "--camera-id=2"]
        let c = ProfileControls(options: options)
        #expect(c.maxSize == 1080)
        #expect(c.codec == nil)
        #expect(c.source == .screen)
        #expect(c.crop == "1224:1440:0:0")
        #expect(c.extra == ["--video-source=camera", "-m1024", "--window-title=My Phone",
                            "--video-codec=vp8", "--camera-id=2"])
        #expect(Set(c.options) == Set(options))
    }

    @Test func `changing a control changes only its option`() {
        var c = ProfileControls(options: Profile.defaults[0].options + ["--power-off-on-close"])
        c.maxSize = 1440
        c.audio = true
        c.source = .backCamera
        #expect(c.options == ["--video-source=camera", "--camera-facing=back", "--max-size=1440", "--max-fps=60",
                              "--video-bit-rate=8M", "--always-on-top", "--power-off-on-close"])
    }

    @Test func `the editor saves description, icon and name together`() throws {
        var config = Config(devices: [DeviceConfig(serial: "A", profile: "Crisp")])
        try config.updateProfile("Crisp", newName: "Reading", options: ["--max-fps=30"], description: "  For text ", icon: " ")
        let p = try #require(config.profile(named: "Reading"))
        #expect(p.options == ["--max-fps=30"])
        #expect(p.description == "For text")
        #expect(p.icon == nil)
        #expect(config.device("A")?.profile == "Reading")
        #expect(throws: ConfigEditError.noOptions) {
            try config.updateProfile("Reading", newName: "R", options: [], description: nil, icon: nil)
        }
    }
}

// MARK: Failures

struct ProfileFailureTests {
    let policy = MirrorRestartPolicy()

    @Test func `an immediate failure of a session the user started is not restarted`() {
        #expect(policy.decide(exitStatus: 1, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(2))
            == .failedToStart)
        // A camera that is not there: status 2, but the server said why.
        #expect(policy.decide(exitStatus: 2, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(1),
                              serverError: true) == .failedToStart)
        // Status 2 without a server error (the Device went away) is restarted as before.
        #expect(policy.decide(exitStatus: 2, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(1))
            == .restart(attempt: 1, delay: .seconds(1)))
        // Later, or during restarts, the usual rule applies.
        #expect(policy.decide(exitStatus: 1, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(10))
            == .restart(attempt: 1, delay: .seconds(1)))
        #expect(policy.decide(exitStatus: 1, stoppedByUser: false, isRecording: false, previousAttempts: 1, ranFor: .seconds(1))
            == .restart(attempt: 2, delay: .seconds(2)))
        #expect(policy.decide(exitStatus: 0, stoppedByUser: false, isRecording: false, previousAttempts: 0, ranFor: .seconds(1)) == .stay)
    }

    @Test func `the reason is read from scrcpy's log`() {
        let av1 = """
        [server] INFO: Device: [Maker] Model (Android 13)
        [server] ERROR: Could not create default video encoder for av1
        List of video encoders:
            --video-codec=h264 --video-encoder=c2.example.avc.encoder (hw)
        [server] ERROR: Exception on thread Thread[video,5,main]
        java.lang.IllegalArgumentException: Failed to initialize video/av01
        ERROR: "adb reverse --remove" exited unexpectedly
        ERROR: Server connection failed
        """
        #expect(ScrcpyFailure.reason(fromLog: av1) == "the device has no AV1 video encoder")
        #expect(ScrcpyFailure.hasServerError(av1))
        #expect(ScrcpyFailure.reason(fromLog: "[server] ERROR: Could not create video encoder for h265") == "the device has no H.265 video encoder")
        #expect(ScrcpyFailure.reason(fromLog: "ERROR: Demuxer 'video': stream disabled\n[server] ERROR: Camera with id 9 not found")
            == "camera with id 9 not found")
        #expect(ScrcpyFailure.reason(fromLog: "ERROR: Server connection failed\nERROR: Could not find any ADB device") == "Could not find any ADB device")
        #expect(ScrcpyFailure.reason(fromLog: "INFO: all fine\nWARN: Device disconnected") == nil)
        #expect(!ScrcpyFailure.hasServerError("ERROR: Server connection failed"))
    }
}

// MARK: Apps and App Windows

struct AppListTests {
    static let listOutput = """
    scrcpy 5.1 <https://github.com/Genymobile/scrcpy>
    INFO: ADB device found:
    INFO:     -->   (tcpip)  10.0.0.2:41234          device  Phone
    /opt/homebrew/share/scrcpy/scrcpy-server: 1 file pushed, 0 skipped.
    [server] INFO: Device: [Maker] Phone (Android 13)
    [server] INFO: List of apps:
     * Calculator                     com.example.calculator
     - Zebra Notes                    org.zebra.notes
     - Amazon Shopping                in.example.shop.android.shopping
     * Settings                       com.android.settings
     - Amazon Shopping                in.example.shop.android.shopping
     - 2048                           com.game_2048.app
    """

    @Test func `parses names with spaces, the system flag, and sorts user apps first`() {
        let apps = AppListParser.parse(Self.listOutput)
        #expect(apps == [
            AndroidApp(name: "2048", package: "com.game_2048.app", isSystem: false),
            AndroidApp(name: "Amazon Shopping", package: "in.example.shop.android.shopping", isSystem: false),
            AndroidApp(name: "Zebra Notes", package: "org.zebra.notes", isSystem: false),
            AndroidApp(name: "Calculator", package: "com.example.calculator", isSystem: true),
            AndroidApp(name: "Settings", package: "com.android.settings", isSystem: true),
        ])
    }

    @Test func `filtering by name or package, system apps behind a switch`() {
        let apps = AppListParser.parse(Self.listOutput)
        #expect(AppListParser.filter(apps, query: "", showSystem: false).count == 3)
        #expect(AppListParser.filter(apps, query: "calc", showSystem: false).isEmpty)
        #expect(AppListParser.filter(apps, query: "calc", showSystem: true).map(\.name) == ["Calculator"])
        #expect(AppListParser.filter(apps, query: "zebra.notes", showSystem: false).map(\.name) == ["Zebra Notes"])
    }

    @Test func `app names come from the cache, then remembered apps, then the package`() {
        let apps = AppListParser.parse(Self.listOutput)
        #expect(AppNames.name(for: "org.zebra.notes", apps: apps, remembered: []) == "Zebra Notes")
        #expect(AppNames.name(for: "com.x.mail", apps: nil, remembered: [AppRef(package: "com.x.mail", name: "Mail X")]) == "Mail X")
        #expect(AppNames.name(for: "com.miui.calculator", apps: nil, remembered: []) == "Calculator")
        #expect(AppNames.fallback("single") == "Single")
    }

    @Test func `recent apps move to the front, are capped, and skip pinned ones in the menu`() {
        var device = DeviceConfig(serial: "A")
        for i in 1...12 { device.noteOpened(AppRef(package: "p.app\(i)", name: "App \(i)")) }
        #expect(device.recentApps.count == DeviceConfig.recentAppsLimit)
        #expect(device.recentApps.first?.package == "p.app12")
        device.noteOpened(AppRef(package: "p.app5", name: "App Five"))
        #expect(device.recentApps.first == AppRef(package: "p.app5", name: "App Five"))
        #expect(device.recentApps.filter { $0.package == "p.app5" }.count == 1)
        device.togglePin(AppRef(package: "p.app12", name: "App 12"))
        #expect(device.pinnedApps.map(\.package) == ["p.app12"])
        #expect(device.recentAppsToShow.map(\.package) == ["p.app5", "p.app11", "p.app10", "p.app9", "p.app8"])
        device.togglePin(AppRef(package: "p.app12", name: "App 12"))
        #expect(device.pinnedApps.isEmpty)
    }

    @Test func `pinned and recent apps round-trip and are optional in the file`() throws {
        var device = DeviceConfig(serial: "A")
        device.pinnedApps = [AppRef(package: "a.b", name: "AB")]
        device.recentApps = [AppRef(package: "c.d", name: "CD")]
        device.notifications = true
        let data = try JSONEncoder().encode(device)
        #expect(try JSONDecoder().decode(DeviceConfig.self, from: data) == device)
        let plain = try JSONDecoder().decode(DeviceConfig.self, from: Data(#"{"serial":"A"}"#.utf8))
        #expect(plain.pinnedApps.isEmpty && plain.recentApps.isEmpty && !plain.notifications)
        let text = String(decoding: try JSONEncoder().encode(DeviceConfig(serial: "B")), as: UTF8.self)
        #expect(!text.contains("pinnedApps") && !text.contains("notifications"))
    }
}

struct AppWindowTests {
    @Test func `desktop-shaped: 80 percent of the height, 16 by 10, capped at 90 percent of the width`() {
        // A 16:10 Retina display: 2880x1800 pixels.
        #expect(AppWindow.size(displayPixelWidth: 2880, displayPixelHeight: 1800) == .init(width: 2304, height: 1440))
        // A narrow (portrait) display: the width cap wins and the height follows the ratio.
        #expect(AppWindow.size(displayPixelWidth: 1080, displayPixelHeight: 1920) == .init(width: 968, height: 600))
        // Multiples of 8.
        let odd = AppWindow.size(displayPixelWidth: 3024, displayPixelHeight: 1964)!
        #expect(odd.width % 8 == 0 && odd.height % 8 == 0)
        #expect(odd.height <= 1964 * 8 / 10)
        #expect(AppWindow.size(displayPixelWidth: 0, displayPixelHeight: 0) == nil)
    }

    @Test func `an app's window takes the Device's screen shape at a Mirroring window's height`() {
        let phone = AppWindow.screenShape(wmSize: "Physical size: 1080x2400\n")
        #expect(phone == .init(width: 1080, height: 2400))
        #expect(AppWindow.size(displayPixelWidth: 2880, displayPixelHeight: 1800, shape: phone!) == .init(width: 648, height: 1440))
        // An override wins; a TV stays landscape; nonsense gives nil.
        #expect(AppWindow.screenShape(wmSize: "Physical size: 1080x2400\nOverride size: 720x1600\n") == .init(width: 720, height: 1600))
        #expect(AppWindow.size(displayPixelWidth: 2880, displayPixelHeight: 1800, shape: .init(width: 1920, height: 1080)) == .init(width: 2560, height: 1440))
        #expect(AppWindow.screenShape(wmSize: "error: closed") == nil)
    }

    @Test func `an app's screen is the Device's own size and density, in a window of a given height`() {
        let both = "Physical size: 1080x2400\nPhysical density: 440\nOverride density: 400\n"
        #expect(AppWindow.screenShape(wmSize: both) == .init(width: 1080, height: 2400))
        #expect(AppWindow.screenDensity(wmDensity: both) == 400)
        #expect(AppWindow.screenDensity(wmDensity: "error: closed") == nil)
        let args = AppWindow.arguments(package: "a.b", title: "T", adbSerial: "S", size: .init(width: 1080, height: 2400), dpi: 440,
                                       flexible: false, windowHeight: 1768)
        #expect(args == ["--new-display=1080x2400/440", "--window-height=1768", "--start-app=a.b", "--no-audio", "--window-title=T", "--serial=S"])
    }

    @Test func `arguments for an app and for a Desktop`() {
        let size = AppWindow.Size(width: 2304, height: 1440)
        let title = AppWindow.title(appName: "Calculator", deviceName: "Desk Phone")
        #expect(title == "Calculator · Desk Phone")
        #expect(AppWindow.arguments(package: "com.example.calculator", title: title, adbSerial: "10.0.0.2:5555", size: size, dpi: 240) == [
            "--new-display=2304x1440/240", "--flex-display", "--start-app=com.example.calculator", "--no-audio",
            "--window-title=Calculator · Desk Phone", "--serial=10.0.0.2:5555",
        ])
        let desktop = AppWindow.arguments(package: nil, title: AppWindow.title(appName: nil, deviceName: "P"), adbSerial: "S",
                                          size: nil, dpi: 320)
        #expect(desktop == ["--new-display=/320", "--flex-display", "--no-audio", "--window-title=Desktop · P", "--serial=S"])
    }

    @Test func `an App Window follows the audio, always on top and keep awake switches`() {
        let on = AppWindow.arguments(package: "a.b", title: "T", adbSerial: "S", size: nil, dpi: 240,
                                     switches: .init(audio: true, alwaysOnTop: true, stayAwake: true))
        #expect(on == ["--new-display=/240", "--flex-display", "--start-app=a.b", "--always-on-top", "--stay-awake",
                       "--window-title=T", "--serial=S"])
        #expect(ScrcpyArguments.playsAudio(on))
        #expect(!ScrcpyArguments.playsAudio(AppWindow.arguments(package: nil, title: "T", adbSerial: "S", size: nil, dpi: 240)))
    }

    @Test func `icon helper commands take only package names and its output is parsed`() {
        let args = AppIconFetcher.fetchArguments(adbSerial: "S", packages: ["a.b", "x; rm -rf /", "c.d_e"])
        #expect(args == ["-s", "S", "exec-out", "CLASSPATH=/data/local/tmp/droidbar-icons.dex app_process / droidbar.AppIcons 96 a.b c.d_e"])
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let output = """
        java.io.FileNotFoundException: /data/system/x.xml
        \tat android.os.Parcel.readException(Parcel.java:1)

        droidbar-icon\ta.b\t\(png.base64EncodedString())
        droidbar-icon\tgone.app\t
        droidbar-icon\tnot.png\t\(Data([1, 2, 3]).base64EncodedString())
        """
        #expect(AppIconFetcher.parse(output) == ["a.b": png])
    }

    @Test func `icons are cached per Device and package`() {
        let cache = AppIconCache(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: cache.directory) }
        #expect(!cache.has(device: "10.0.0.2:5555", package: "a.b"))
        cache.store(Data([1]), device: "10.0.0.2:5555", package: "a.b")
        #expect(cache.has(device: "10.0.0.2:5555", package: "a.b"))
        #expect(cache.url(device: "10.0.0.2:5555", package: "a.b").path.hasSuffix("/10.0.0.2-5555/a.b.png"))
    }

    @Test func `keyboard and mouse uses OTG over USB`() {
        #expect(OtgMode.arguments(usbSerial: "USB1", title: "Keyboard & Mouse · P") == ["--otg", "--window-title=Keyboard & Mouse · P", "--serial=USB1"])
    }

    func snapshot(windows: [AppWindowRow], pinned: [AppRef] = [], recent: [AppRef] = []) -> (DeviceRow, Snapshot) {
        var row = Stage2MenuTests().device(.connected)
        row.pinnedApps = pinned
        row.recentApps = recent
        var snapshot = Stage2MenuTests().snapshot()
        snapshot.devices = [row]
        snapshot.appWindows = windows
        return (row, snapshot)
    }

    @Test func `Open App lists open windows, pinned, recent, then All Apps and New Desktop`() throws {
        let window = AppWindowRow(pid: 42, deviceID: "S", package: "a.calc", title: "Calc · Phone")
        let (row, snap) = snapshot(windows: [window, AppWindowRow(pid: 7, deviceID: "OTHER", package: "x.y", title: "Other")],
                                   pinned: [AppRef(package: "a.mail", name: "Mail")], recent: [AppRef(package: "a.calc", name: "Calc")])
        let open = try #require(Stage2MenuTests().item(MenuBuilder.deviceSubmenu(row, snapshot: snap), "Open App"))
        let children = try #require(open.children)
        #expect(Stage2MenuTests().titles(children) == ["Calc · Phone", "Mail", "Calc", "All Apps…", "New Desktop"])
        #expect(open.detail == "1")
        let first = try #require(Stage2MenuTests().item(children, "Calc · Phone"))
        #expect(first.checked && first.action == .focusAppWindow(pid: 42))
        #expect(Stage2MenuTests().item(children, "Mail")?.action == .openApp("S", package: "a.mail"))
        #expect(Stage2MenuTests().item(children, "All Apps…")?.action == .showAllApps("S"))
        #expect(Stage2MenuTests().item(children, "New Desktop")?.action == .openApp("S", package: nil))
        #expect(snap.anyMirroring)
    }

    @Test func `the new rows keep the menu's shape when status changes`() {
        var (row, snap) = snapshot(windows: [])
        let before = MenuBuilder.deviceSubmenu(row, snapshot: snap)
        row.notifications = true
        row.keyboardAndMouse = .running
        row.route = .usb
        snap.macNotificationsDenied = true
        let after = MenuBuilder.deviceSubmenu(row, snapshot: snap)
        #expect(MenuEntry.sameShape(before, after))
        let titles = Stage2MenuTests().titles(after)
        #expect(titles.contains("Stop Keyboard & Mouse"))
        let bell = Stage2MenuTests().item(after, "Show Notifications on Mac")
        #expect(bell?.checked == true)
        #expect(bell?.subtitle == "Allow Droidbar in System Settings › Notifications")
    }

    @Test func `keyboard and mouse needs USB`() {
        var (row, snap) = snapshot(windows: [])
        row.route = .wirelessDebugging
        let wifi = Stage2MenuTests().item(MenuBuilder.deviceSubmenu(row, snapshot: snap), "Use Mac Keyboard & Mouse")
        #expect(wifi?.enabled == false)
        #expect(wifi?.subtitle == "Connect by USB to use this")
        row.route = .usb
        snap.devices = [row]
        #expect(Stage2MenuTests().item(MenuBuilder.deviceSubmenu(row, snapshot: snap), "Use Mac Keyboard & Mouse")?.enabled == true)
    }
}

// MARK: Notification Mirroring

struct NotificationParsingTests {
    @Test func `parses raw and time-prefixed notification_enqueue lines`() throws {
        let raw = "[10361,5365,com.example.chat,73001,agent-activity,0,Notification(channel=agent shortcut=null contentView=null vibrate=null sound=null defaults=0x0 flags=0x10 color=0xff7dd3fc groupKey=silent vis=PRIVATE),0]"
        let event = try #require(NotificationEnqueue.parse(raw))
        #expect(event == NotificationEnqueue(uid: 10361, package: "com.example.chat", id: 73001, tag: "agent-activity", user: 0, flags: 0x10))
        #expect(event.key == "0|com.example.chat|73001|agent-activity|10361")
        #expect(event.isShowable)

        let prefixed = "12-17 09:07:19.112  1640  1640 I notification_enqueue: [2000,7209,com.android.shell,2020,null,0,Notification(channel=shell_cmd flags=0x0 color=0x00000000 vis=PRIVATE),0]"
        let shell = try #require(NotificationEnqueue.parse(prefixed))
        #expect(shell.package == "com.android.shell" && shell.tag == "null" && shell.flags == 0)

        // A tag with commas.
        let commas = try #require(NotificationEnqueue.parse("[1,2,a.b,3,x,y,z,10,Notification(flags=0x0),0]"))
        #expect(commas.tag == "x,y,z" && commas.user == 10)

        #expect(NotificationEnqueue.parse("--------- beginning of events") == nil)
        #expect(NotificationEnqueue.parse("[1,2,a.b,3,t,0,Notification(no flags here),0]") == nil)
    }

    @Test func `ongoing notifications and group summaries are ignored`() throws {
        let ongoing = try #require(NotificationEnqueue.parse("[1,2,a.music,3,null,0,Notification(flags=0xa),0]"))
        #expect(ongoing.isOngoing && !ongoing.isShowable)
        let summary = try #require(NotificationEnqueue.parse("[1,2,a.mail,3,null,0,Notification(flags=0x200),0]"))
        #expect(summary.isGroupSummary && !summary.isShowable)
        let both = try #require(NotificationEnqueue.parse("[1,2,a.mail,3,null,0,Notification(flags=0x210),0]"))
        #expect(!both.isShowable)
    }

    @Test func `Android 16 prints flags by name or in decimal`() throws {
        let named = try #require(NotificationEnqueue.parse("[2000,1,com.android.shell,0,0|com.android.shell|g:Aggregate_AlertingSection,0,Notification(channel=x defaults=0 flags=LOCAL_ONLY|GROUP_SUMMARY|AUTOGROUP_SUMMARY color=0x0),0]"))
        #expect(named.isGroupSummary && named.tag == "0|com.android.shell|g:Aggregate_AlertingSection")
        let ongoing = try #require(NotificationEnqueue.parse("[1,2,a.b,3,null,0,Notification(flags=ONGOING_EVENT|NO_CLEAR),0]"))
        #expect(ongoing.isOngoing)
        let zero = try #require(NotificationEnqueue.parse("[2000,1,com.android.shell,2020,t,0,Notification(defaults=0 flags=0 color=0x0),0]"))
        #expect(zero.flags == 0 && zero.isShowable)
    }

    @Test func `logcat arguments start at the given time`() {
        let args = NotificationEnqueue.logcatArguments(adbSerial: "S", since: Date(timeIntervalSince1970: 1_800_000_000.25))
        #expect(args == ["-s", "S", "logcat", "-b", "events", "-v", "raw", "-T", "1800000000.250", "notification_enqueue:I", "*:S"])
    }

    static let dump = """
    Current Notification Manager state:
      Notification List:
        NotificationRecord(0x0abc: pkg=com.example.chat user=UserHandle{0} id=73001 tag=agent-activity importance=4 key=0|com.example.chat|73001|agent-activity|10361: Notification(channel=agent flags=0x10 vis=PRIVATE))
          uid=10361 userId=0
          notification=
                extras={
                    android.title=String (Build finished)
                    android.reduced.images=Boolean (true)
                    android.text=SpannableString (All 12 checks passed (nice))
                    android.appInfo=ApplicationInfo (ApplicationInfo{1 com.example.chat})
                }
        NotificationRecord(0x0def: pkg=com.example.social user=UserHandle{0} id=64 tag=direct|123;thread_id:456;type:rr importance=4 key=0|com.example.social|64|direct|123;thread_id:456;type:rr|10391: Notification(channel=dm flags=0x11))
          notification=
                extras={
                    android.title=String (Someone)
                    android.subText=null
                }
        NotificationRecord(0x0fed: pkg=com.example.quiet user=UserHandle{0} id=5 tag=null importance=2 key=0|com.example.quiet|5|null|10400: Notification(channel=low flags=0x0))
                extras={
                    android.title=String (Low priority)
                    android.text=String ()
                }
    """

    @Test func `dumpsys records give key, importance, title and text`() throws {
        let records = NotificationRecord.parse(Self.dump)
        #expect(records.count == 3)
        #expect(records[0] == NotificationRecord(key: "0|com.example.chat|73001|agent-activity|10361", package: "com.example.chat",
                                                 id: 73001, importance: 4, title: "Build finished", text: "All 12 checks passed (nice)"))
        #expect(records[1].key == "0|com.example.social|64|direct|123;thread_id:456;type:rr|10391")
        #expect(records[1].title == "Someone" && records[1].text == nil)
        #expect(records[2].importance == 2 && records[2].text == nil)
    }

    @Test func `events match records, and quiet or empty ones are not shown`() throws {
        let records = NotificationRecord.parse(Self.dump)
        let chat = NotificationEnqueue(uid: 10361, package: "com.example.chat", id: 73001, tag: "agent-activity", user: 0, flags: 0)
        let shown = try #require(MirroredNotification.make(event: chat, record: NotificationRecord.match(chat, in: records),
                                                           deviceID: "D", deviceName: "Desk Phone", appName: "Chat"))
        #expect(shown.macTitle == "Chat · Desk Phone")
        #expect(shown.title == "Build finished")
        let quiet = NotificationEnqueue(uid: 10400, package: "com.example.quiet", id: 5, tag: "null", user: 0, flags: 0)
        #expect(MirroredNotification.make(event: quiet, record: NotificationRecord.match(quiet, in: records), deviceID: "D",
                                          deviceName: "P", appName: "Q") == nil)
        // A different tag still matches by package and id.
        let retagged = NotificationEnqueue(uid: 1, package: "com.example.chat", id: 73001, tag: "other", user: 0, flags: 0)
        #expect(NotificationRecord.match(retagged, in: records)?.title == "Build finished")
        #expect(MirroredNotification.make(event: chat, record: nil, deviceID: "D", deviceName: "P", appName: "C") == nil)
    }

    @Test func `the same key with the same text is shown once`() {
        var dedup = NotificationDeduplicator(capacity: 2)
        func show(_ n: MirroredNotification) -> Bool { dedup.isNew(n) }
        let a = MirroredNotification(deviceID: "D", deviceName: "P", package: "p", appName: "A", title: "T", text: "one", key: "k1")
        #expect(show(a))
        #expect(!show(a))
        var changed = a
        changed.text = "two"
        #expect(show(changed))
        var otherDevice = a
        otherDevice.deviceID = "E"
        #expect(show(otherDevice))
        // Capacity is bounded: the oldest key is forgotten.
        var b = a
        b.key = "k2"
        #expect(show(b))
        #expect(show(a))
    }
}

struct LineStreamTests {
    @Test func `lines arrive as the process writes them, and the stream ends with it`() async throws {
        let stream = try LineStream(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf 'one\\ntwo\\nthree'"])
        var lines: [String] = []
        for await line in stream.lines { lines.append(line) }
        #expect(lines == ["one", "two", "three"])
        #expect(!stream.isRunning)
    }

    @Test func `stop ends a process that would run on`() async throws {
        let stream = try LineStream(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo ready; exec sleep 30"])
        var lines: [String] = []
        for await line in stream.lines {
            lines.append(line)
            stream.stop()
        }
        #expect(lines == ["ready"])
        #expect(!stream.isRunning)
    }
}

struct NotificationManagerTests {
    @Test func `a stream runs while the switch is on, and a notification is read and shown once`() async throws {
        let dir = try TempDir()
        let runner = DumpsysRunner(base: Stage2ManagerTests().baseRunner(), dump: NotificationParsingTests.dump)
        let line = "[10361,1,com.example.chat,73001,agent-activity,0,Notification(flags=0x0),0]"
        let ongoing = "[10361,1,com.example.music,9,null,0,Notification(flags=0x62),0]"
        let config = Config(devices: [DeviceConfig(serial: "USB123", nickname: "Desk Phone")])
        var environment = DeviceManager.Environment(
            runner: runner,
            resolver: ToolResolver(environment: [:], homeDirectory: "/nonexistent", isExecutable: { $0.hasPrefix("/fake/") }))
        let started = CallLog()
        environment.lineStream = { _, args in
            started.append(args)
            // The same line twice (an app re-posting), then an ongoing one; then stay open.
            return try LineStream(URL(fileURLWithPath: "/bin/sh"),
                                  arguments: ["-c", "echo '\(line)'; echo '\(line)'; echo '\(ongoing)'; exec sleep 30"])
        }
        var c = config
        c.tools = ToolPaths(adb: "/fake/adb", scrcpy: "/fake/scrcpy")
        try dir.configFile.write(c)
        let manager = DeviceManager(configFile: dir.configFile, environment: environment)
        let (events, continuation) = AsyncStream.makeStream(of: ManagerEvent.self)
        await manager.setEventHandler { continuation.yield($0) }
        await manager.refresh()
        #expect(started.count == 0)

        await manager.toggleNotifications("USB123")
        #expect(started.count == 1)
        #expect(started.last?.starts(with: ["-s", "USB123", "logcat", "-b", "events", "-v", "raw", "-T"]) == true)
        #expect(await manager.snapshot().devices.first?.notificationsStreaming == true)

        var shown: [MirroredNotification] = []
        for await event in events {
            if case let .notification(n) = event { shown.append(n); break }
        }
        #expect(shown.first?.title == "Build finished")
        #expect(shown.first?.appName == "Chat")
        #expect(shown.first?.macTitle == "Chat · Desk Phone")
        #expect(runner.dumps.withLock { $0 } == 1)

        // A refresh does not start a second stream.
        await manager.refresh()
        #expect(started.count == 1)

        await manager.pauseNotifications("lock", paused: true)
        await manager.pauseNotifications("sleep", paused: true)
        await manager.pauseNotifications("lock", paused: false)
        #expect(await manager.notificationStreamDevices().isEmpty)
        await manager.pauseNotifications("sleep", paused: false)
        #expect(started.count == 2)
        await manager.toggleNotifications("USB123")
        #expect(await manager.notificationStreamDevices().isEmpty)
        #expect(await manager.snapshot().devices.first?.notificationsStreaming == false)
    }
}

/// A thread-safe list of the argument lists a factory was called with.
final class CallLog: Sendable {
    private let calls = OSAllocatedUnfairLock<[[String]]>(initialState: [])
    func append(_ args: [String]) { calls.withLock { $0.append(args) } }
    var count: Int { calls.withLock { $0.count } }
    var last: [String]? { calls.withLock { $0.last } }
}

/// Answers `dumpsys notification` with a fixture and everything else like the base runner.
final class DumpsysRunner: CommandRunning {
    let base: FakeRunner
    let dump: String
    let dumps = OSAllocatedUnfairLock(initialState: 0)

    init(base: FakeRunner, dump: String) {
        self.base = base
        self.dump = dump
    }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async -> ProcessResult {
        if arguments.contains("dumpsys") && arguments.contains("notification") {
            dumps.withLock { $0 += 1 }
            return ProcessResult(exitCode: 0, stdout: dump)
        }
        return await base.run(executable, arguments, environment: environment, timeout: timeout)
    }
}
