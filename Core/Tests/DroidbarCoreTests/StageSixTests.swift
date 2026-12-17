
import Foundation
import Testing
@testable import DroidbarCore

@Test func verificationCodes() {
    #expect(oneTimeCode("OTP 012345") == "012345")
    #expect(oneTimeCode("order 123456") == nil)
    #expect(oneTimeCode("code 1234 or 5678") == nil)
}

@Test func quickOpenNeedsConnection() { #expect(Snapshot.empty.quickOpenDevice == nil) }

@Test func lowBattery() {
    #expect(Battery("level: 20\nstatus: 3")?.low == true)
    #expect(Battery("level: 20\nstatus: 2")?.low == false)
    #expect(Battery("") == nil)
}

@Test func wirelessService() {
    let listing = """
    a _adb-tls-connect._tcp. desk:43210
    b _adb-tls-pairing._tcp desk:43211
    c _adb-tls-connect._tcp other:43212
    """
    #expect(AdbParser.wirelessPorts(listing, host: "desk") == [43210])
}

@Test func migratemutedPackages() throws {
    let device = try JSONDecoder().decode(DeviceConfig.self, from: Data(#"{"nickname":"Desk","serial":"fixture"}"#.utf8))
    #expect(device.nickname == "Desk")
    #expect(device.mutedPackages == [])
}

@Test func migrateEveryday() throws {
    let device = try JSONDecoder().decode(DeviceConfig.self, from: Data(#"{"serial":"fixture"}"#.utf8))
    #expect(!device.everyday30)
}

@Test func soundModes() {
    #expect(MediaMode.listen.options.contains("--audio-dup"))
    #expect(MediaMode.output.options.contains("--audio-source=output"))
    #expect(MediaMode.mic.options.contains("--no-window"))
}

@Test func cameraModes() {
    #expect(MediaMode.front.options.contains("--camera-facing=front"))
    #expect(MediaMode.torch.options.contains("--camera-torch"))
    #expect(MediaMode.zoom.options.contains("--camera-zoom=2"))
    #expect(RecordingPath.recordedFile(in: MediaMode.cameraRecord.options) != nil)
}

@Test func webcamPixels() {
    #expect(MediaMode.webcam.options.contains("--window-width=1280"))
    #expect(MediaMode.webcam.options.contains("--camera-facing=front"))
}

@Test func privateOutput() async {
    let result = await ProcessRunner().run(URL(fileURLWithPath: "/bin/sh"), ["-c", "printf fixture; echo discarded >&2", "--noredact"])
    #expect(result.stdout == "fixture")
    #expect(result.stderr.isEmpty)
}

@Test func handoverUsesWindowlessOutput() {
    #expect(ScrcpyArguments.isWindowless(MediaMode.output.options))
    #expect(ScrcpyArguments.playsAudio(MediaMode.output.options))
}

@Test func lockUsesSleep() { #expect(PhoneControl.lock.details.2 == "input keyevent 223") }

@Test func sendInput() {
    #expect(DeviceManager.sendArguments("link", value: "file:///tmp") == nil)
    #expect(DeviceManager.sendArguments("text", value: "$(whoami)")?.last == "input text '$(whoami)'")
}

@Test func imageFolders() {
    #expect(DeviceManager.imageScript("photo")?.contains("DCIM/Camera") == true)
    #expect(DeviceManager.imageScript("other") == nil)
}

@Test func distinctAppPreferences() {
    #expect(AppWindow.preferenceKey("a", "pkg") != AppWindow.preferenceKey("b", "pkg"))
}

@Test func developerPackageValidation() {
    #expect(DeviceManager.developerScript("clear", value: "com.example; exit") == nil)
    #expect(DeviceManager.developerScript("log", value: "com.example") == "pidof -s com.example")
}

@Test func backgroundLimit() {
    let profile = Profile(name: "Test", options: ["--time-limit=5"])
    #expect(profile.backgroundRecording(seconds: 3).options == ["--no-window", "--no-playback", "--time-limit=3"])
    #expect(profile.backgroundRecording(seconds: nil).options == ["--no-window", "--no-playback"])
}

@Test func profileFrame() {
    let options = ["--crop=800:600:0:10", "--capture-orientation=@90"]
    #expect(ProfileControls(options: options).options == options)
    #expect(!ProfileControls(options: ["--crop=10:0:0:0"]).validFrame)
}

@Test func muteSelectionPreservesHiddenPackages() {
    var selection = MutedApps(["hidden", "first"])
    selection.toggle("first")
    selection.toggle("second")
    #expect(selection.packages == ["hidden", "second"])
}

@Test func notificationLookupDeadlines() {
    let event = ContinuousClock.now
    let first = NotificationStream.deadline(after: event, lastLookup: nil)
    #expect(first == event + .milliseconds(400))
    for offset in [10, 900, 1999] {
        #expect(NotificationStream.deadline(after: first + .milliseconds(offset), lastLookup: first) == first + .seconds(2))
    }
    #expect(NotificationStream.deadline(after: first + .seconds(3), lastLookup: first) == first + .milliseconds(3400))
}

@Test func privateUnicodeInput() async {
    let fixture = "नमस्ते\n世界🙂"
    #expect(DeviceManager.sendArguments("text", value: fixture) == nil)
    let bytes = Data(fixture.utf8)
    let check = "test \"$(wc -c)\" -eq \(bytes.count)"
    #expect(await ProcessRunner().sendPrivateInput(bytes, to: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", check]))
}

@Test func cameraZoomSettings() throws {
    var device = try JSONDecoder().decode(DeviceConfig.self, from: Data(#"{"serial":"fixture"}"#.utf8))
    #expect(device.cameraZoom == .normal)
    #expect(MediaMode.back.options(zoom: device.cameraZoom) == MediaMode.back.options)
    device.cameraZoom = .five
    let encoded = try JSONEncoder().encode(device)
    #expect(try JSONDecoder().decode(DeviceConfig.self, from: encoded).cameraZoom == .five)
    for mode in [MediaMode.front, .back, .torch, .cameraRecord, .webcam] {
        #expect(mode.options(zoom: .five).contains("--camera-zoom=5"))
        #expect(mode.options(zoom: .double).contains("--camera-zoom=2"))
    }
    #expect(MediaMode.listen.options(zoom: .five) == MediaMode.listen.options)
}
