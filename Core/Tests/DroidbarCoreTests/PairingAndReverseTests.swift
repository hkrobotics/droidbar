import Foundation
import Testing
@testable import DroidbarCore

struct PairParserTests {
    @Test func `success, with and without a guid`() {
        let ok = ProcessResult(exitCode: 0, stdout: "Successfully paired to 192.168.1.40:37123 [guid=adb-ABC123-xYz]\n")
        #expect(AdbParser.parsePair(ok) == .paired(guid: "adb-ABC123-xYz"))
        let bare = ProcessResult(exitCode: 0, stdout: "Successfully paired to 192.168.1.40:37123\n")
        #expect(AdbParser.parsePair(bare) == .paired(guid: nil))
    }

    @Test func `wrong code`() {
        let r = ProcessResult(exitCode: 1, stdout: "", stderr: "Failed: Wrong password or connection was dropped.\n")
        #expect(AdbParser.parsePair(r) == .wrongCode)
        #expect(!AdbParser.parsePair(r).isPaired)
    }

    @Test(arguments: [
        "error: protocol fault (couldn't read status message): Undefined error: 0",
        "Failed: Unable to start pairing client.",
        "failed to connect to 10.0.0.9:1234: Connection refused",
    ])
    func `unreachable pairing port`(_ text: String) {
        guard case let .failed(message) = AdbParser.parsePair(ProcessResult(exitCode: 1, stdout: "", stderr: text)) else {
            Issue.record("expected failure"); return
        }
        #expect(message.contains("pairing port"))
    }

    @Test func `timeout and unknown output`() {
        let slow = ProcessResult(exitCode: 15, stdout: "", timedOut: true)
        guard case let .failed(m) = AdbParser.parsePair(slow) else { Issue.record("expected failure"); return }
        #expect(m.contains("did not answer"))
        #expect(AdbParser.parsePair(ProcessResult(exitCode: 1, stdout: "something odd")) == .failed("something odd"))
        #expect(AdbParser.parsePair(ProcessResult(exitCode: 1, stdout: "")) == .failed("adb pair failed"))
    }

    @Test func `validates the Pair window's fields`() throws {
        #expect(try PairRequest.validate(ip: " 10.0.0.5 ", port: "37123", code: "123 456").get()
            == PairRequest(ip: "10.0.0.5", port: 37123, code: "123456"))
        #expect(PairRequest(ip: "10.0.0.5", port: 37123, code: "123456").arguments == ["pair", "10.0.0.5:37123", "123456"])
        #expect(PairRequest.validate(ip: "pixel", port: "1", code: "123456") == .failure(.badIP))
        #expect(PairRequest.validate(ip: "10.0.0.5", port: "70000", code: "123456") == .failure(.badPort))
        #expect(PairRequest.validate(ip: "10.0.0.5", port: "", code: "123456") == .failure(.badPort))
        #expect(PairRequest.validate(ip: "10.0.0.5", port: "1", code: "12345") == .failure(.badCode))
        #expect(PairRequest.validate(ip: "10.0.0.5", port: "1", code: "12345a") == .failure(.badCode))
    }
}

struct PortReverseTests {
    @Test func `parses adb reverse --list`() {
        let output = """
        emulator-5554 tcp:8081 tcp:8081
        UsbFfs tcp:3000 tcp:3001
        host-19 localabstract:foo tcp:9000

        """
        #expect(PortReverses.parseList(output) == [
            ReverseRule(devicePort: 8081, hostPort: 8081),
            ReverseRule(devicePort: 3000, hostPort: 3001),
        ])
        #expect(PortReverses.parseList("").isEmpty)
    }

    @Test func `wanted is shared then own, once each, valid ports only`() {
        #expect(PortReverses.wanted(shared: [8081, 3000], own: [3000, 9090, 0, 70000]) == [8081, 3000, 9090])
        #expect(PortReverses.wanted(shared: [], own: []).isEmpty)
    }

    @Test func `only missing reverses are applied`() {
        let active = [ReverseRule(devicePort: 8081, hostPort: 8081), ReverseRule(devicePort: 3000, hostPort: 4000)]
        #expect(PortReverses.missing(wanted: [8081], active: active).isEmpty)
        // 3000 is reversed, but to a different Mac port, so it is applied again.
        #expect(PortReverses.missing(wanted: [8081, 3000, 9090], active: active) == [3000, 9090])
        #expect(PortReverses.missing(wanted: [], active: active).isEmpty)
    }

    @Test func `submenu rows mark source and activity`() {
        let rows = PortReverses.rows(shared: [8081], own: [3000],
                                     active: [ReverseRule(devicePort: 8081, hostPort: 8081), ReverseRule(devicePort: 5000, hostPort: 6000)])
        #expect(rows == [
            PortReverseRow(devicePort: 8081, hostPort: 8081, source: .shared, active: true),
            PortReverseRow(devicePort: 3000, hostPort: 3000, source: .device, active: false),
            PortReverseRow(devicePort: 5000, hostPort: 6000, source: .other, active: true),
        ])
        #expect(rows[2].title == "tcp:5000 → Mac tcp:6000")
    }

    @Test func `reads typed ports`() {
        #expect(PortReverses.parsePort(" 8081 ") == 8081)
        #expect(PortReverses.parsePort("tcp:3000") == 3000)
        #expect(PortReverses.parsePort("0") == nil)
        #expect(PortReverses.parsePort("http") == nil)
    }
}
