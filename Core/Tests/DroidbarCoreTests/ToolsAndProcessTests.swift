import Foundation
import Testing
@testable import DroidbarCore

struct ToolResolverTests {
    func resolver(existing: Set<String>, env: [String: String] = [:]) -> ToolResolver {
        ToolResolver(environment: env, homeDirectory: "/Users/test", isExecutable: { existing.contains($0) })
    }

    @Test func `config override wins`() {
        let r = resolver(existing: ["/Users/test/bin/adb", "/opt/homebrew/bin/adb"])
        #expect(r.resolve(.adb, override: "~/bin/adb") == "/Users/test/bin/adb")
    }

    @Test func `a broken override falls through to the SDK`() {
        let r = resolver(existing: ["/Users/test/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb"])
        #expect(r.resolve(.adb, override: "/nope/adb") == "/Users/test/Library/Android/sdk/platform-tools/adb")
    }

    @Test func `ANDROID_HOME comes before the default SDK`() {
        let r = resolver(existing: ["/sdk/platform-tools/adb", "/Users/test/Library/Android/sdk/platform-tools/adb"],
                         env: ["ANDROID_HOME": "/sdk"])
        #expect(r.resolve(.adb, override: nil) == "/sdk/platform-tools/adb")
    }

    @Test func `scrcpy is found in Homebrew, then PATH`() {
        #expect(resolver(existing: ["/opt/homebrew/bin/scrcpy", "/usr/local/bin/scrcpy"]).resolve(.scrcpy, override: nil) == "/opt/homebrew/bin/scrcpy")
        #expect(resolver(existing: ["/x/bin/scrcpy"], env: ["PATH": "/usr/bin:/x/bin"]).resolve(.scrcpy, override: nil) == "/x/bin/scrcpy")
    }

    @Test func `a missing tool resolves to nil`() {
        #expect(resolver(existing: []).resolve(.emulator, override: nil) == nil)
        #expect(resolver(existing: []).candidates(for: .emulator, override: nil).first == "/Users/test/Library/Android/sdk/emulator/emulator")
    }
}

struct ProcessRunnerTests {
    @Test func `captures stdout, stderr and exit code`() async {
        let result = await ProcessRunner().run(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo out; echo err >&2; exit 3"])
        #expect(result.stdout == "out\n")
        #expect(result.stderr == "err\n")
        #expect(result.exitCode == 3)
        #expect(!result.timedOut)
    }

    @Test func `does not wait for a child that keeps the output open`() async {
        let start = ContinuousClock.now
        let result = await ProcessRunner().run(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 5 & echo started"], timeout: .seconds(4))
        #expect(result.stdout == "started\n")
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func `times out and kills a tool that hangs`() async {
        let start = ContinuousClock.now
        let result = await ProcessRunner().run(URL(fileURLWithPath: "/bin/sleep"), ["10"], timeout: .milliseconds(300))
        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func `a missing executable fails without throwing`() async {
        let result = await ProcessRunner().run(URL(fileURLWithPath: "/nonexistent/tool"), [])
        #expect(result.exitCode == -1)
        #expect(!result.succeeded)
    }

    @Test func `detached processes are spawned and their exit is seen`() async throws {
        let pid = try DetachedProcess.spawn(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 4"], environment: [:], logFile: nil)
        let watcher = ProcessExitWatcher()
        let status: Int32? = await withCheckedContinuation { continuation in
            watcher.watch(pid) { continuation.resume(returning: $0) }
        }
        #expect(status == 4)
    }
}

struct PortScannerTests {
    /// Opens a listening socket on 127.0.0.1 and returns its fd and port.
    func listen() throws -> (Int32, Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0)
        try #require(Darwin.listen(fd, 16) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &length) }
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    @Test func `finds an open port in a range`() async throws {
        let (fd, port) = try listen()
        defer { close(fd) }
        let low = max(1025, port - 500)
        let open = await PortScanner().openPorts(host: "127.0.0.1", ports: low...(port + 500))
        #expect(open.contains(port))
    }

    @Test func `classifies open and closed`() async throws {
        let (fd, port) = try listen()
        let scanner = PortScanner()
        #expect(await scanner.probe(ScanTarget(host: "127.0.0.1", port: port)) == .open)
        close(fd)
        #expect(await scanner.probe(ScanTarget(host: "127.0.0.1", port: port)) == .closed)
        #expect(await scanner.probe(ScanTarget(host: "not-an-ip", port: 1)) == .unreachable)
    }

    @Test func `subnet hosts skip our own address`() {
        let hosts = LocalNetwork.subnetHosts(around: "192.168.1.20")
        #expect(hosts.count == 253)
        #expect(!hosts.contains("192.168.1.20"))
        #expect(hosts.first == "192.168.1.1")
        #expect(LocalNetwork.isPrivateIPv4("172.20.1.1"))
        #expect(!LocalNetwork.isPrivateIPv4("8.8.8.8"))
    }
}
