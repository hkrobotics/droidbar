import Foundation
import Testing
@testable import DroidbarCore

struct ScrcpyTests {
    let everyday = Profile.defaults[0]
    /// A Profile with record placeholders, as users may still have one.
    let record = Profile(name: "Record", options: ["--max-size=1080", "--record={recordings}/{name}-{timestamp}.mp4"])
    func context(_ name: String = "Desk Phone", serial: String = "10.0.0.2:5555") -> ScrcpyArguments.Context {
        .init(nickname: name, adbSerial: serial, recordingsFolder: "~/Movies/Droidbar",
              date: Date(timeIntervalSince1970: 0), homeDirectory: "/Users/test")
    }

    @Test func `unset overrides leave the Profile alone, then title and serial`() {
        let args = ScrcpyArguments.build(profile: everyday, overrides: MirrorOverrides(), context: context())
        #expect(args == ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M", "--no-audio",
                         "--always-on-top", "--window-title=Desk Phone", "--serial=10.0.0.2:5555"])
        let plain = ScrcpyArguments.build(profile: Profile(name: "P", options: ["--max-fps=30"]), overrides: MirrorOverrides(),
                                          context: context())
        #expect(plain == ["--max-fps=30", "--window-title=Desk Phone", "--serial=10.0.0.2:5555"])
    }

    @Test func `only set overrides change the options`() {
        let profile = Profile(name: "P", options: ["--max-fps=30", "--no-audio", "--always-on-top", "-S"])
        let audioOnly = ScrcpyArguments.build(profile: profile, overrides: MirrorOverrides(audio: true), context: context())
        #expect(audioOnly == ["--max-fps=30", "--always-on-top", "-S", "--window-title=Desk Phone", "--serial=10.0.0.2:5555"])
        let off = ScrcpyArguments.build(profile: profile, overrides: MirrorOverrides(alwaysOnTop: false, screenOff: false, stayAwake: true),
                                        context: context())
        #expect(off == ["--max-fps=30", "--no-audio", "--stay-awake", "--window-title=Desk Phone", "--serial=10.0.0.2:5555"])
        let noAudio = ScrcpyArguments.build(profile: Profile(name: "W", options: ["--fullscreen"]),
                                            overrides: MirrorOverrides(audio: false), context: context())
        #expect(noAudio == ["--fullscreen", "--no-audio", "--window-title=Desk Phone", "--serial=10.0.0.2:5555"])
    }

    @Test func `overrides replace Profile options`() {
        let overrides = MirrorOverrides(maxSize: 720, audio: true, alwaysOnTop: false, screenOff: true, stayAwake: true)
        let profile = Profile(name: "P", options: ["--max-size=1080", "--no-audio", "--always-on-top", "--serial=old", "-s", "--max-fps=30"])
        let args = ScrcpyArguments.build(profile: profile, overrides: overrides, context: context())
        #expect(args == ["--max-fps=30", "--max-size=720", "--turn-screen-off", "--stay-awake",
                         "--window-title=Desk Phone", "--serial=10.0.0.2:5555"])
    }

    @Test func `screen off already in the Profile is not duplicated`() {
        let screenOff = Profile.defaults.first { $0.name == "Desk" }!
        let args = ScrcpyArguments.build(profile: screenOff, overrides: MirrorOverrides(screenOff: true), context: context())
        #expect(args.filter { $0 == "--turn-screen-off" }.count == 1)
    }

    @Test func `Record expands placeholders`() {
        let args = ScrcpyArguments.build(profile: record, overrides: MirrorOverrides(), context: context("TV: Den/1"))
        let option = args.first { $0.hasPrefix("--record=") }
        let expectedStamp: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            return f.string(from: Date(timeIntervalSince1970: 0))
        }()
        #expect(option == "--record=/Users/test/Movies/Droidbar/TV- Den-1-\(expectedStamp).mp4")
        #expect(ScrcpyArguments.recordingDirectory(in: args) == "/Users/test/Movies/Droidbar")
        #expect(args.contains("--window-title=TV: Den/1"))
    }

    @Test func `finds running scrcpy processes and their serials`() {
        let ps = """
          101 /opt/homebrew/bin/scrcpy --max-size=1080 --window-title=Fire TV --serial=10.0.0.5:5555
          102 scrcpy -s R5CT1234ABC
          103 /usr/local/bin/scrcpy -sABC
          104 /usr/bin/vim scrcpy --serial=X
          105 /opt/homebrew/Cellar/scrcpy/5.1/bin/scrcpy --serial 10.0.0.6:41000 --no-audio
          106 /opt/homebrew/bin/scrcpy
          107 /Applications/Thing.app/Contents/MacOS/scrcpy-helper --serial=Y
        """
        let found = ScrcpyProcessParser.parse(ps)
        #expect(found == [
            RunningScrcpy(pid: 101, adbSerial: "10.0.0.5:5555"),
            RunningScrcpy(pid: 102, adbSerial: "R5CT1234ABC"),
            RunningScrcpy(pid: 103, adbSerial: "ABC"),
            RunningScrcpy(pid: 105, adbSerial: "10.0.0.6:41000"),
            RunningScrcpy(pid: 106, adbSerial: nil),
        ])
    }

    @Test func `the window opens at the given height unless the Profile sizes it`() {
        var context = ScrcpyArguments.Context(nickname: "A", adbSerial: "S", recordingsFolder: "~/x")
        context.windowHeight = 900
        let plain = ScrcpyArguments.build(profile: Profile(name: "P", options: ["--max-size=1080"]),
                                          overrides: MirrorOverrides(), context: context)
        #expect(plain.contains("--window-height=900"))
        for option in ["--window-height=400", "--window-width=300", "--fullscreen"] {
            let sized = ScrcpyArguments.build(profile: Profile(name: "P", options: [option]),
                                              overrides: MirrorOverrides(), context: context)
            #expect(!sized.contains("--window-height=900"))
            #expect(sized.contains(option))
        }
        context.windowHeight = nil
        let none = ScrcpyArguments.build(profile: Profile(name: "P", options: []), overrides: MirrorOverrides(), context: context)
        #expect(!none.contains { $0.hasPrefix("--window-height") })
    }
}
