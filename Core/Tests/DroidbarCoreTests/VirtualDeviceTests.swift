import Foundation
import Testing
@testable import DroidbarCore

struct EmulatorParserTests {
    @Test func `lists AVDs and skips log lines`() {
        let output = """
        INFO    | Storing crashdata in: /tmp/android-x/emu-crash.db
        Medium_Phone
        Pixel_9_API_36
        TV.1080p-API_34

        """
        #expect(EmulatorParser.parseAVDs(output) == ["Medium_Phone", "Pixel_9_API_36", "TV.1080p-API_34"])
        #expect(EmulatorParser.parseAVDs("").isEmpty)
    }

    @Test func `reads the AVD name of a running emulator`() {
        #expect(EmulatorParser.parseAVDName("Medium_Phone\r\nOK\r\n") == "Medium_Phone")
        #expect(EmulatorParser.parseAVDName("OK\n") == nil)
        #expect(EmulatorParser.parseAVDName("KO: unknown command\n") == nil)
        #expect(EmulatorParser.parseAVDName("error: device offline\n") == nil)
    }

    @Test func `picks a free console port and builds start arguments`() {
        #expect(EmulatorParser.consolePort(ofSerial: "emulator-5556") == 5556)
        #expect(EmulatorParser.consolePort(ofSerial: "R5CT1234") == nil)
        #expect(EmulatorParser.freeConsolePort(used: []) == 5554)
        #expect(EmulatorParser.freeConsolePort(used: [5554, 5556]) == 5558)
        #expect(EmulatorParser.startArguments(avd: "A", port: 5554, mode: .normal) == ["-avd", "A", "-port", "5554"])
        #expect(EmulatorParser.startArguments(avd: "A", port: 5556, mode: .coldBoot).last == "-no-snapshot-load")
        #expect(EmulatorParser.startArguments(avd: "A", port: 5556, mode: .wipeData).last == "-wipe-data")
    }
}

struct SimctlTests {
    static let fixture = """
    {
      "devices" : {
        "com.apple.CoreSimulator.SimRuntime.iOS-26-0" : [
          { "udid" : "OLD-1", "name" : "iPhone 16", "state" : "Shutdown", "isAvailable" : true }
        ],
        "com.apple.CoreSimulator.SimRuntime.iOS-27-2" : [
          { "udid" : "A-1", "name" : "iPhone 18 Pro", "state" : "Shutdown", "isAvailable" : true,
            "lastUsedAt" : "2026-12-10T06:25:18Z" },
          { "udid" : "A-2", "name" : "iPhone Air", "state" : "Booted", "isAvailable" : true },
          { "udid" : "A-3", "name" : "iPad Pro 11-inch (M5)", "state" : "Shutdown", "isAvailable" : true,
            "lastBootedAt" : "2026-12-11T08:00:00Z" },
          { "udid" : "A-4", "name" : "Broken", "state" : "Shutdown", "isAvailable" : false }
        ],
        "com.apple.CoreSimulator.SimRuntime.watchOS-12-0" : [ ]
      }
    }
    """

    @Test func `parses simctl JSON`() throws {
        let sims = try #require(SimctlParser.parse(Self.fixture))
        #expect(sims.map(\.udid) == ["A-3", "A-1", "A-2", "OLD-1"]) // newest runtime first, then by name
        let air = try #require(sims.first { $0.udid == "A-2" })
        #expect(air.isBooted)
        #expect(air.runtime == "iOS 27.2")
        #expect(sims.first { $0.udid == "A-1" }?.lastBootedAt == Date(timeIntervalSince1970: 1_796_883_918))
        #expect(SimctlParser.parse("xcrun: error: unable to find utility \"simctl\"") == nil)
    }

    @Test func `runtime names`() {
        #expect(SimctlParser.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-27-2") == "iOS 27.2")
        #expect(SimctlParser.runtimeName("com.apple.CoreSimulator.SimRuntime.watchOS-11-0") == "watchOS 11.0")
    }

    @Test func `booted and recently used go on top, the rest are grouped by runtime`() throws {
        let sims = try #require(SimctlParser.parse(Self.fixture))
        let (recent, more) = SimulatorList.split(sims)
        #expect(recent.map(\.udid) == ["A-2", "A-3", "A-1"]) // booted, then most recently booted
        #expect(more.map(\.runtime) == ["iOS 26.0"])
        #expect(more.first?.simulators.map(\.udid) == ["OLD-1"])
    }

    @Test func `the recent list is capped, booted ones always shown`() {
        let base = Date(timeIntervalSince1970: 1_000)
        var sims = (0..<8).map { i in
            SimulatorRow(udid: "U\(i)", name: "S\(i)", runtime: "iOS 27.2", runtimeIdentifier: "x",
                         state: "Shutdown", lastBootedAt: base.addingTimeInterval(Double(i)))
        }
        sims.append(SimulatorRow(udid: "B", name: "Booted", runtime: "iOS 27.2", runtimeIdentifier: "x", state: "Booted"))
        let (recent, more) = SimulatorList.split(sims, limit: 3)
        #expect(recent.map(\.udid) == ["B", "U7", "U6"])
        #expect(more.flatMap(\.simulators).count == 6)
    }
}

struct CustomCommandTests {
    @Test func `substitutes and quotes placeholders`() {
        let context = CommandContext(serial: "192.168.1.9:41000", ip: "192.168.1.9", name: #"Bob's "Pixel" 7"#, udid: nil)
        let expanded = CustomCommandRunner.expand("adb -s {serial} shell echo {name} {udid} at {ip} {other}", context: context)
        #expect(expanded == #"adb -s '192.168.1.9:41000' shell echo 'Bob'\''s "Pixel" 7' '' at '192.168.1.9' {other}"#)
    }

    @Test func `a value containing a placeholder is not expanded again`() {
        let expanded = CustomCommandRunner.expand("{name} {serial}", context: CommandContext(serial: "S", name: "{serial}"))
        #expect(expanded == "'{serial}' 'S'")
    }

    @Test func `quoted values survive the shell`() async {
        let name = #"Desk "TV" — it's $HOME `x` \n"#
        let args = CustomCommandRunner.arguments("printf %s {name}", context: CommandContext(name: name))
        let result = await ProcessRunner().run(URL(fileURLWithPath: "/bin/zsh"), ["-fc", args[1]], timeout: .seconds(10))
        #expect(result.stdout == name)
    }

    @Test func `environment carries ADB and ANDROID_SERIAL`() {
        let env = CustomCommandRunner.environment(base: ["PATH": "/usr/bin", "ANDROID_SERIAL": "stale"], adb: "/sdk/adb",
                                                  context: CommandContext(serial: "emulator-5554"))
        #expect(env["ADB"] == "/sdk/adb")
        #expect(env["ANDROID_SERIAL"] == "emulator-5554")
        #expect(env["PATH"] == "/usr/bin")
        let sim = CustomCommandRunner.environment(base: ["ANDROID_SERIAL": "stale"], adb: nil, context: CommandContext(udid: "U"))
        #expect(sim["ANDROID_SERIAL"] == nil)
    }

    @Test func `targets match subjects`() {
        let commands = [
            CustomCommand(name: "Logcat", command: "x", target: .devices),
            CustomCommand(name: "Reset", command: "x", target: .emulators),
            CustomCommand(name: "Shot", command: "x", target: .simulators),
            CustomCommand(name: "Echo", command: "x", target: .all),
        ]
        #expect(CustomCommand.matching(commands, .device("S")) == [0, 3])
        #expect(CustomCommand.matching(commands, .emulator("A")) == [1, 3])
        #expect(CustomCommand.matching(commands, .simulator("U")) == [2, 3])
        #expect(CustomCommand.matching([], .device("S")).isEmpty)
    }

    @Test func `failure detail is the tail of stderr`() {
        let stderr = (1...10).map { "line \($0)" }.joined(separator: "\n")
        #expect(CustomCommandRunner.failureDetail(ProcessResult(exitCode: 1, stdout: "out", stderr: stderr), maxLines: 2) == "line 9\nline 10")
        #expect(CustomCommandRunner.failureDetail(ProcessResult(exitCode: 1, stdout: "only stdout\n")) == "only stdout")
        #expect(CustomCommandRunner.failureDetail(ProcessResult(exitCode: 3, stdout: "")) == "Exited with status 3")
        #expect(CustomCommandRunner.failureDetail(ProcessResult(exitCode: 15, stdout: "", timedOut: true)).hasPrefix("Timed out"))
    }

    @Test func `a missing target in the config means devices`() throws {
        let json = #"{"name": "Logcat", "command": "adb logcat"}"#
        let command = try JSONDecoder().decode(CustomCommand.self, from: Data(json.utf8))
        #expect(command.target == .devices)
    }
}
