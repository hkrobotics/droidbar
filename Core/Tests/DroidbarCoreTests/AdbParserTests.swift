import Testing
@testable import DroidbarCore

struct AdbParserTests {
    static let devicesFixture = """
    * daemon not running; starting now at tcp:5037
    * daemon started successfully
    List of devices attached
    R5CT1234ABC            device usb:1-1 product:o1sxx model:SM_G991B device:o1s transport_id:3
    192.168.50.20:5555     device product:sabrina model:Chromecast device:sabrina transport_id:7
    192.168.50.21:41873    device product:mojito model:Redmi_Note_10 device:mojito transport_id:8
    adb-9A281FFAZ00123-vW3pQe._adb-tls-connect._tcp device product:panther model:Pixel_7 device:panther transport_id:9
    adb-HT7A1B2C3D-AbCdEf._adb._tcp device product:foo model:Foo device:foo transport_id:12
    192.168.50.30:5555     offline transport_id:10
    0123456789ABCDEF       unauthorized usb:1-2 transport_id:11
    FEDCBA9876543210       no permissions (missing udev rules? user is in the plugdev group); see [http://developer.android.com/tools/device.html] usb:1-3 transport_id:13
    emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1

    """

    @Test func `parses every kind of devices line`() throws {
        let list = AdbParser.parseDevices(Self.devicesFixture)
        #expect(list.count == 9)

        let usb = list[0]
        #expect(usb.id == "R5CT1234ABC")
        #expect(usb.state == .device)
        #expect(usb.route == .usb)
        #expect(usb.serialHint == "R5CT1234ABC")
        #expect(usb.model == "SM_G991B")
        #expect(usb.transportID == "3")
        #expect(usb.ip == nil)

        let pinned = list[1]
        #expect(pinned.route == .pinnedPort)
        #expect(pinned.ip == "192.168.50.20")
        #expect(pinned.port == 5555)
        #expect(pinned.serialHint == nil)

        let wireless = list[2]
        #expect(wireless.route == .wirelessDebugging)
        #expect(wireless.port == 41873)

        let mdns = list[3]
        #expect(mdns.route == .wirelessDebugging)
        #expect(mdns.serialHint == "9A281FFAZ00123")
        #expect(mdns.ip == nil)
        #expect(mdns.model == "Pixel_7")

        let classicMDNS = list[4]
        #expect(classicMDNS.route == .pinnedPort)
        #expect(classicMDNS.serialHint == "HT7A1B2C3D")

        #expect(list[5].state == .offline)
        #expect(list[5].route == .pinnedPort)
        #expect(list[6].state == .unauthorized)
        #expect(list[6].route == .usb)
        #expect(list[7].state == .noPermissions)
        #expect(list[7].transportID == "13")
        #expect(list[8].isEmulator)
    }

    @Test func `empty device list`() {
        #expect(AdbParser.parseDevices("List of devices attached\n\n").isEmpty)
        #expect(AdbParser.parseDevices("").isEmpty)
    }

    @Test(arguments: [
        ("connected to 192.168.1.5:5555", ConnectOutcome.connected),
        ("already connected to 192.168.1.5:5555", .connected),
        ("failed to connect to '192.168.1.5:5555': Connection refused", .refused),
        ("failed to authenticate to 192.168.1.5:41234", .unauthorized),
        ("failed to connect to '192.168.1.5:5555': No route to host", .unreachable),
        ("failed to connect to '192.168.1.5:5555': Operation timed out", .unreachable),
    ])
    func `classifies adb connect output`(output: String, expected: ConnectOutcome) {
        #expect(AdbParser.parseConnect(output) == expected)
    }

    @Test func `unknown connect output is a failure with the text`() {
        #expect(AdbParser.parseConnect("something odd\n") == .failed("something odd"))
    }

    @Test func `splits addresses`() {
        #expect(AdbParser.splitAddress("10.0.0.2:5555").map { [$0.0, String($0.1)] } == ["10.0.0.2", "5555"])
        #expect(AdbParser.splitAddress("[fe80::1]:40000").map { [$0.0, String($0.1)] } == ["fe80::1", "40000"])
        #expect(AdbParser.splitAddress("R5CT1234ABC") == nil)
        #expect(AdbParser.splitAddress("host:name:5555") == nil)
    }

    static func identifyOutput(characteristics: String, leanback: String, tcpPort: String? = nil) -> String {
        """
        [ro.build.characteristics]: [\(characteristics)]
        [ro.product.manufacturer]: [Xiaomi]
        [ro.product.model]: [Redmi Note 10]
        [ro.serialno]: [abc123]
        \(tcpPort.map { "[service.adb.tcp.port]: [\($0)]" } ?? "")
        [ro.empty]: []
        __droidbar__
        \(leanback)
        __droidbar__
        30: wlan0    inet 192.168.50.21/24 brd 192.168.50.255 scope global wlan0\\       valid_lft forever preferred_lft forever
        """
    }

    @Test func `identifies a phone`() {
        let props = AdbParser.parseIdentify(Self.identifyOutput(characteristics: "nosdcard", leanback: "false"))
        #expect(props.serial == "abc123")
        #expect(props.model == "Redmi Note 10")
        #expect(props.manufacturer == "Xiaomi")
        #expect(props.kind == .phone)
        #expect(props.wifiIP == "192.168.50.21")
        #expect(props.tcpPort == nil)
        #expect(!props.isListeningOnPinnedPort)
    }

    @Test func `identifies a TV by characteristics or leanback`() {
        let byTraits = AdbParser.parseIdentify(Self.identifyOutput(characteristics: "tv,nosdcard", leanback: "true", tcpPort: "5555"))
        #expect(byTraits.kind == .tv)
        #expect(byTraits.isListeningOnPinnedPort)
        let byFeature = AdbParser.parseIdentify(Self.identifyOutput(characteristics: "default", leanback: "true"))
        #expect(byFeature.kind == .tv)
    }

    @Test func `missing sections still parse`() {
        let props = AdbParser.parseIdentify("[ro.serialno]: [XYZ]\n")
        #expect(props.serial == "XYZ")
        #expect(props.wifiIP == nil)
        #expect(!props.hasLeanback)
    }
}
