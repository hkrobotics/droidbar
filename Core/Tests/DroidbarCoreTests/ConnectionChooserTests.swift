import Testing
@testable import DroidbarCore

struct ConnectionChooserTests {
    let usb = AdbConnection(id: "SERIAL1", state: .device, route: .usb, serialHint: "SERIAL1")
    let pinned = AdbConnection(id: "10.0.0.5:5555", state: .device, route: .pinnedPort, ip: "10.0.0.5", port: 5555)
    let wireless = AdbConnection(id: "10.0.0.5:41000", state: .device, route: .wirelessDebugging, ip: "10.0.0.5", port: 41000)
    let mdns = AdbConnection(id: "adb-SERIAL1-abc._adb-tls-connect._tcp", state: .device, route: .wirelessDebugging, serialHint: "SERIAL1")

    @Test func `USB beats everything and the network connections are dropped`() {
        let choice = ConnectionChooser.choose([wireless, pinned, usb])
        #expect(choice.keep == usb)
        #expect(Set(choice.drop.map(\.id)) == [pinned.id, wireless.id])
    }

    @Test func `Pinned Port beats Wireless debugging`() {
        let choice = ConnectionChooser.choose([mdns, wireless, pinned])
        #expect(choice.keep == pinned)
        #expect(Set(choice.drop.map(\.id)) == [mdns.id, wireless.id])
    }

    @Test func `ip and port beats an mDNS name on the same route`() {
        let choice = ConnectionChooser.choose([mdns, wireless])
        #expect(choice.keep == wireless)
        #expect(choice.drop == [mdns])
    }

    @Test func `offline connections are never kept but are dropped beside an online one`() {
        var offlineUSB = usb
        offlineUSB.state = .offline
        var offlinePinned = pinned
        offlinePinned.state = .offline
        let choice = ConnectionChooser.choose([offlineUSB, offlinePinned, wireless])
        #expect(choice.keep == wireless)
        #expect(choice.drop == [offlinePinned])
    }

    @Test func `nothing online keeps nothing and drops nothing`() {
        var unauthorized = pinned
        unauthorized.state = .unauthorized
        let choice = ConnectionChooser.choose([unauthorized])
        #expect(choice.keep == nil)
        #expect(choice.drop.isEmpty)
        #expect(ConnectionChooser.best([unauthorized]) == unauthorized)
    }

    @Test func `a single connection is kept`() {
        #expect(ConnectionChooser.choose([wireless]) == .init(keep: wireless, drop: []))
    }
}
