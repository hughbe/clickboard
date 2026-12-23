import Communicate
import Darwin
import Foundation
import Testing
@testable import ClickboardKit
@testable import ClickboardServer

@Suite("Wake details")
struct WakeDetailsTests {
    @Test("The message that wakes a Mac repeats its hardware address 16 times")
    func magicPacket() throws {
        let packet = try #require(WakeDetails.magicPacket(for: "a4:83:e7:01:02:ff"))
        #expect(packet.count == 102)
        #expect(packet.prefix(6).allSatisfy { $0 == 0xFF })
        for repeated in 0..<16 {
            #expect(Array(packet.dropFirst(6 + repeated * 6).prefix(6)) == [0xA4, 0x83, 0xE7, 1, 2, 0xFF])
        }
    }

    @Test("Text that isn't a hardware address makes no message", arguments: ["", "a4:83:e7:01:02", "a4:83:e7:01:02:03:04", "a4:83:e7:01:02:zz", "a4:83:e7:01:02:", "a483e7010203", "a4:83:e7:01:02:+3f"])
    func invalidAddress(_ address: String) {
        #expect(WakeDetails.magicPacket(for: address) == nil)
    }

    @Test("Each Mac has its own saved details, which can be replaced and removed")
    func saving() throws {
        let suite = "ClickboardTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DeviceIdentity().publicIdentity, second = DeviceIdentity().publicIdentity
        var details = WakeDetails(interfaces: [.init(hardwareAddress: "a4:83:e7:01:02:03", host: "10.0.0.2")], port: 5000, isAllowed: true)
        #expect(WakeDetails.saved(for: first, in: defaults) == nil)
        WakeDetails.save(details, for: first, in: defaults)
        WakeDetails.save(details, for: second, in: defaults)
        details.port = 6000
        WakeDetails.save(details, for: first, in: defaults)
        #expect(WakeDetails.saved(for: first, in: defaults)?.port == 6000)
        WakeDetails.save(nil, for: first, in: defaults)
        #expect(WakeDetails.saved(for: first, in: defaults) == nil)
        #expect(WakeDetails.saved(for: second, in: defaults)?.port == 5000)
    }

    @Test("The setting for waking is read from what pmset prints")
    func setting() {
        #expect(NetworkInterfaces.wakesForNetwork(settings: "Currently in use:\n standby   1\n womp                 1\n sleep 1 (sleep prevented by powerd)\n") == true)
        #expect(NetworkInterfaces.wakesForNetwork(settings: " womp 0\n") == false)
        #expect(NetworkInterfaces.wakesForNetwork(settings: " standby 1\n") == nil)
    }

    @Test("The Mac's own addresses are valid")
    func interfaces() {
        for interface in NetworkInterfaces.current() {
            #expect(WakeDetails.magicPacket(for: interface.hardwareAddress) != nil)
            var address = in_addr()
            #expect(inet_pton(AF_INET, interface.host, &address) == 1)
        }
    }

    @Test("The message reaches the Mac's address")
    func sending() async throws {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: UInt16 = try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try #require(bind(descriptor, $0, length) == 0)
                try #require(getsockname(descriptor, $0, &length) == 0)
            }
            return UInt16(bigEndian: pointer.pointee.sin_port)
        }
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        await WakeDetails(interfaces: [.init(hardwareAddress: "02:00:00:00:00:01", host: "127.0.0.1")], port: 1).sendMagicPackets(port: port)
        var received = [UInt8](repeating: 0, count: 200)
        let count = recv(descriptor, &received, received.count, 0)
        #expect(Data(received.prefix(max(count, 0))) == WakeDetails.magicPacket(for: "02:00:00:00:00:01"))
    }
}

@Suite("Three-finger swipes")
struct SwipeTests {
    @Test("A swipe goes where the fingers mostly moved, once they have moved far enough")
    func direction() {
        #expect(PointerMath.swipe(dx: 0, dy: -45) == .up)
        #expect(PointerMath.swipe(dx: 10, dy: 60) == .down)
        #expect(PointerMath.swipe(dx: -50, dy: 12) == .left)
        #expect(PointerMath.swipe(dx: 50, dy: -12) == .right)
        #expect(PointerMath.swipe(dx: 30, dy: -39) == nil)
        #expect(PointerMath.swipe(dx: 60, dy: 55) == nil)
    }

    @Test("Swiping left shows the desktop to the right, as on a Mac's own trackpad")
    func keys() {
        #expect(PointerMath.Swipe.allCases.map(\.key) == [.upArrow, .downArrow, .rightArrow, .leftArrow])
    }

    @Test("Three fingers don't scroll, even when one has been lifted")
    func noScrolling() {
        func movement(_ fingers: Int, _ maximum: Int) -> PointerMath.TrackpadMovement? {
            PointerMath.trackpadMovement(fingers: fingers, maximumFingers: maximum, distance: 50, isDragging: false)
        }
        #expect(movement(3, 3) == nil && movement(2, 3) == nil && movement(1, 3) == nil)
        #expect(movement(2, 2) == .scroll)
    }
}

/// The Mac "sleeps" when its server is stopped, and wakes when another starts on the same port.
@MainActor
@Suite("Waking a Mac", .serialized, .timeLimit(.minutes(1)))
final class WakeTests {
    let host = RecordingHost()
    let mac = DeviceIdentity(), phone = DeviceIdentity()
    let trustedPhones = TrustedDevices(defaults: nil), trustedMacs = TrustedDevices(defaults: nil)
    let suite = "ClickboardTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        host.wakeInterfaces = [.init(hardwareAddress: "02:00:00:00:00:01", host: "127.0.0.1")]
    }

    isolated deinit { defaults.removePersistentDomain(forName: suite) }

    private func startServer(port: UInt16? = nil, identity: DeviceIdentity? = nil, phones: TrustedDevices? = nil) async throws -> RemoteServer {
        let server = RemoteServer(name: "Test Mac", identity: identity ?? mac, host: host, trustedDevices: phones ?? trustedPhones, port: port, advertise: false)
        await eventually {
            // The system may not have released the port of the server that just stopped. This does nothing
            // while the server is starting or running.
            server.start()
            return server.listeningPort != nil
        }
        #expect(server.listeningPort != nil, "The server's state is \(String(describing: server.listenerState)).")
        return server
    }

    /// Pairs, then puts the Mac to sleep.
    private func sleepingMac(wakeTime: Duration = .seconds(30)) async throws -> (client: RemoteClient, mac: TrustedDevice, port: UInt16) {
        let server = try await startServer()
        let port = try #require(server.listeningPort)
        let client = RemoteClient(name: "Phone", identity: { [phone] in phone }, trustedMacs: trustedMacs, wakeTime: wakeTime, defaults: defaults)
        client.connect(host: "127.0.0.1", port: port)
        await eventually { client.pairing.request != nil }
        client.pairing.submit(try #require(server.pairing.requests.first?.code))
        await eventually { client.isConnected }
        let device = try #require(client.state.mac)
        client.send(.power(.sleep))
        await eventually { host.commands.contains(.power(.sleep)) }
        await server.disconnectAll()
        await eventually { client.state == .disconnected }
        // The user asked for this, so it isn't a problem to report.
        #expect(client.alert == nil)
        server.stop()
        host.commands = []
        return (client, device, port)
    }

    @Test("The phone keeps trying until the Mac is awake, then turns on its display")
    func wakes() async throws {
        let (client, device, port) = try await sleepingMac()
        #expect(client.canWake(device))
        client.wake(device)
        #expect(client.state == .waking(device))
        try await Task.sleep(for: .seconds(1.5))
        #expect(client.state == .waking(device))
        let server = try await startServer(port: port)
        defer { server.stop() }
        await eventually { client.isConnected }
        await eventually { host.commands == [.power(.wakeDisplay)] }
        #expect(client.pairing.request == nil && client.alert == nil)
        client.disconnect()
    }

    @Test("Cancelling stops the tries")
    func cancels() async throws {
        let (client, device, port) = try await sleepingMac()
        client.wake(device)
        try await Task.sleep(for: .milliseconds(300))
        client.disconnect()
        #expect(client.state == .disconnected)
        let server = try await startServer(port: port)
        defer { server.stop() }
        try await Task.sleep(for: .seconds(2))
        #expect(client.state == .disconnected && client.alert == nil && server.clients.isEmpty)
    }

    @Test("The phone gives up in time, and says so if the Mac's setting is off", arguments: [true, false])
    func givesUp(isAllowed: Bool) async throws {
        host.isWakeAllowed = isAllowed
        let (client, device, _) = try await sleepingMac(wakeTime: .seconds(1))
        client.wake(device)
        await eventually { client.state == .disconnected }
        #expect(client.alert?.contains(isAllowed ? "Couldn’t wake Test Mac" : "Wake for network access") == true)
    }

    @Test("A Mac that forgot the phone asks it to pair again, and a different Mac isn't connected to")
    func otherAnswers() async throws {
        let (client, device, port) = try await sleepingMac(wakeTime: .seconds(2))
        let other = try await startServer(port: port, identity: DeviceIdentity())
        client.wake(device)
        await eventually { client.state == .disconnected }
        #expect(client.alert?.contains("Couldn’t wake") == true)
        #expect(other.clients.isEmpty && other.pairing.requests.isEmpty)
        other.stop()

        let forgetful = try await startServer(port: port, phones: TrustedDevices(defaults: nil))
        defer { forgetful.stop() }
        client.wake(device)
        await eventually { client.state == .disconnected }
        #expect(client.alert?.contains("no longer recognizes this device") == true)
    }

    @Test("Forgetting a Mac also removes how to wake it")
    func forgets() async throws {
        let (client, device, _) = try await sleepingMac()
        client.forget(device)
        #expect(!client.canWake(device))
        client.wake(device)
        #expect(client.state == .disconnected)
    }
}
