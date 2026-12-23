@testable import ClickboardServer
@testable import ClickboardKit
import Communicate
import Foundation
import Network
import Synchronization
import Testing

/// Passes bytes between a phone and a Mac, both on this computer, and cuts them off when told to.
private final class Relay: @unchecked Sendable {
    /// Everything below is used only on this queue.
    private let queue = DispatchQueue(label: "Relay")
    private var target: UInt16
    private var isBlocked = false
    private var acceptedCount = 0
    private var listener: NWListener?
    private var pairs: [(phone: NWConnection, mac: NWConnection)] = []
    /// The Mac's sides that stay open after a cut.
    private var leftOpen: [NWConnection] = []
    /// Keeps the Mac's side open after a cut, like a phone that left the network without a word.
    private let keepsMacSideOpen: Bool

    init(to target: UInt16, keepsMacSideOpen: Bool = false) {
        self.target = target
        self.keepsMacSideOpen = keepsMacSideOpen
    }

    /// Starts accepting connections, and returns the port to connect to.
    func start() async throws -> UInt16 {
        let (ports, continuation) = AsyncStream.makeStream(of: UInt16.self)
        let listener = try NWListener(using: .tcp)
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: if let port = listener?.port { continuation.yield(port.rawValue) }
            case .failed, .cancelled: continuation.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        queue.sync { self.listener = listener }
        listener.start(queue: queue)
        for await port in ports { return port }
        throw CancellationError()
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            for (phone, mac) in pairs { phone.cancel(); mac.cancel() }
            leftOpen.forEach { $0.cancel() }
            (pairs, leftOpen) = ([], [])
        }
    }

    /// How many connections phones have made, including the ones that were blocked.
    var accepted: Int { queue.sync { acceptedCount } }

    /// Ends every connection without a goodbye. While `blocked` is true, new ones end at once.
    func cut(blocked: Bool = false) {
        queue.sync {
            isBlocked = blocked
            for (phone, mac) in pairs {
                phone.cancel()
                if keepsMacSideOpen { leftOpen.append(mac) } else { mac.cancel() }
            }
            pairs = []
        }
    }

    func unblock() { queue.sync { isBlocked = false } }
    func redirect(to target: UInt16) { queue.sync { self.target = target } }

    private func accept(_ phone: NWConnection) {
        acceptedCount += 1
        guard !isBlocked else { return phone.cancel() }
        let mac = NWConnection(host: "127.0.0.1", port: .init(rawValue: target)!, using: .tcp)
        pairs.append((phone, mac))
        phone.start(queue: queue)
        mac.start(queue: queue)
        pipe(from: phone, to: mac)
        pipe(from: mac, to: phone)
    }

    private func pipe(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            // After a cut, the other side must not hear about it from here.
            guard let self, pairs.contains(where: { $0.phone === source || $0.mac === source }) else { return }
            if let content, !content.isEmpty { destination.send(content: content, completion: .idempotent) }
            if isComplete {
                destination.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
            } else if error != nil {
                source.cancel()
                destination.cancel()
            } else {
                pipe(from: source, to: destination)
            }
        }
    }
}

@MainActor
@Suite("Reconnecting", .serialized, .timeLimit(.minutes(1)))
struct ReconnectionTests {
    let host = RecordingHost()
    let server: RemoteServer
    let client: RemoteClient

    init() {
        server = Self.makeServer(host: host)
        client = Self.makeClient()
    }

    private static func makeServer(host: RecordingHost, trusting: TrustedDevices = TrustedDevices(defaults: nil)) -> RemoteServer {
        RemoteServer(name: "Test Mac", identity: DeviceIdentity(), host: host, trustedDevices: trusting, advertise: false)
    }

    private static func makeClient(attempts: Int = 500) -> RemoteClient {
        let identity = DeviceIdentity()
        return RemoteClient(
            name: "Phone",
            identity: { identity },
            trustedMacs: TrustedDevices(defaults: nil),
            reconnectionPolicy: ReconnectionPolicy(maximumAttempts: attempts, attemptTimeout: .seconds(5), maximumDelay: .milliseconds(20)),
            defaults: nil
        )
    }

    private func start(_ server: RemoteServer) async throws -> UInt16 {
        server.start()
        await eventually { server.listeningPort != nil }
        return try #require(server.listeningPort)
    }

    /// Pairs `client` with the server through a relay.
    private func connect(_ client: RemoteClient, keepsMacSideOpen: Bool = false) async throws -> Relay {
        let relay = Relay(to: try await start(server), keepsMacSideOpen: keepsMacSideOpen)
        client.connect(host: "127.0.0.1", port: try await relay.start())
        await eventuallyAsksForCode(client)
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.isConnected && !client.status.runningApps.isEmpty }
        return relay
    }

    private func isReconnecting(_ client: RemoteClient) -> Bool {
        if case .reconnecting = client.state { true } else { false }
    }

    /// Checks that the phone has stopped making connections.
    ///
    /// - Parameter stoppedDuringTry: Whether the phone may have been in the middle of a try when it was
    ///   stopped. That connection can still reach the relay. A phone that keeps trying makes many more,
    ///   because it waits at most 20 milliseconds between tries.
    private func expectNoMoreTries(_ relay: Relay, stoppedDuringTry: Bool = false) async throws {
        let before = relay.accepted
        try await Task.sleep(for: .milliseconds(400))
        #expect(relay.accepted <= before + (stoppedDuringTry ? 1 : 0))
    }

    @Test("After a drop the phone connects again without a code, and commands sent meanwhile are discarded")
    func drop() async throws {
        let relay = try await connect(client)
        defer { relay.stop(); server.stop() }

        relay.cut(blocked: true)
        await eventually { isReconnecting(client) }
        // The remote control stays on screen, so what it shows must stay too.
        #expect(client.state.name == "Test Mac" && client.state.mac != nil && !client.isConnected)
        #expect(client.status.runningApps.map(\.name) == ["Notes"] && client.installedApps.count == 1)
        client.send(.mouse(button: .left, action: .click))
        await eventually { relay.accepted >= 4 }
        #expect(isReconnecting(client))

        relay.unblock()
        await eventually { client.isConnected }
        client.send(.type(text: "Hello"))
        await eventually { !host.commands.isEmpty }
        #expect(host.commands == [.type(text: "Hello")])
        #expect(client.alert == nil && client.pairing.request == nil)
        #expect(server.clients.count == 1 && server.pairing.requests.isEmpty)

        // It works more than once.
        for _ in 0..<5 {
            // The drop can be over too soon to see it in the client's state.
            let earlier = server.clients.first?.id
            relay.cut()
            await eventually { client.isConnected && server.clients.count == 1 && server.clients.first?.id != earlier }
        }
        #expect(client.alert == nil)
        client.disconnect()
        await eventually { server.clients.isEmpty }
    }

    @Test("A phone that comes back before the Mac noticed that it left replaces its earlier connection")
    func staleSession() async throws {
        let relay = try await connect(client, keepsMacSideOpen: true)
        defer { relay.stop(); server.stop() }
        client.send(.mouse(button: .left, action: .press))
        await eventually { host.commands.count == 1 }
        let earlier = try #require(server.clients.first?.id)

        relay.cut()
        await eventually { client.isConnected && server.clients.contains { $0.id != earlier } }
        // The button that the phone was holding doesn't stay down.
        await eventually { host.commands.last == .mouse(button: .left, action: .release) }
        await eventually { server.clients.count == 1 }
        client.send(.type(text: "still here"))
        await eventually { host.commands.last == .type(text: "still here") }
        client.disconnect()
    }

    @Test("The phone doesn't connect again after the Mac says goodbye")
    func macCloses() async throws {
        let relay = try await connect(client)
        defer { relay.stop(); server.stop() }
        await server.disconnectAll()
        #expect(server.clients.isEmpty)
        await eventually { client.state == .disconnected }
        #expect(client.alert == "Test Mac closed the connection.")
        try await expectNoMoreTries(relay)
    }

    @Test("Saying goodbye doesn't wait long for a phone that has gone")
    func goodbyeToMissingPhone() async throws {
        let relay = try await connect(client, keepsMacSideOpen: true)
        defer { relay.stop(); server.stop() }
        relay.cut(blocked: true)
        await eventually { isReconnecting(client) }
        #expect(server.clients.count == 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.clients.count == 1)
        let elapsed = await ContinuousClock().measure { await server.disconnectAll() }
        // It gives up after 2 seconds, but a busy computer needs longer. If it didn't give up, it would
        // wait for as long as the connection stays open.
        #expect(elapsed < .seconds(30))
        await eventually { server.clients.isEmpty }
        client.disconnect()
    }

    @Test("The user can stop reconnecting, connect elsewhere, or forget the Mac")
    func userGivesUp() async throws {
        let relay = try await connect(client)
        defer { relay.stop(); server.stop() }
        relay.cut(blocked: true)
        await eventually { isReconnecting(client) }
        client.disconnect()
        #expect(client.state == .disconnected && client.alert == nil && client.status.runningApps.isEmpty)
        try await expectNoMoreTries(relay, stoppedDuringTry: true)

        // Connecting by hand still needs no code. A new connection replaces the search for the old one.
        let port = try #require(server.listeningPort)
        client.connect(host: "127.0.0.1", port: port)
        await eventually { client.isConnected }
        client.disconnect()
        await eventually { server.clients.isEmpty }

        relay.unblock()
        client.connect(host: "127.0.0.1", port: try await relay.start())
        await eventually { client.isConnected }
        relay.cut(blocked: true)
        await eventually { isReconnecting(client) }
        client.forget(try #require(client.state.mac))
        #expect(client.state == .disconnected && client.trustedMacs.all.isEmpty)
        try await expectNoMoreTries(relay, stoppedDuringTry: true)
    }

    @Test("The phone gives up after the last try and says that the connection was lost")
    func givesUp() async throws {
        let client = Self.makeClient(attempts: 3)
        let relay = try await connect(client)
        defer { relay.stop(); server.stop() }
        relay.cut(blocked: true)
        await eventually { client.state == .disconnected }
        #expect(relay.accepted == 4)
        #expect(client.alert?.hasPrefix("The connection to Test Mac was lost. Check") == true)
    }

    @Test("A Mac that forgot the phone, or another Mac at its address, isn't reconnected to")
    func refused() async throws {
        let relay = try await connect(client)
        defer { relay.stop(); server.stop() }
        relay.cut(blocked: true)
        await eventually { isReconnecting(client) && server.clients.isEmpty }
        server.forget(try #require(server.pairing.trustedDevices.all.first))
        relay.unblock()
        await eventually { client.state == .disconnected }
        #expect(client.alert == "Test Mac no longer recognizes this device. Connect to it again to pair.")
        #expect(client.pairing.request == nil)
        await eventually { server.pairing.requests.isEmpty }
        try await expectNoMoreTries(relay)

        client.connect(host: "127.0.0.1", port: try #require(server.listeningPort))
        await eventuallyAsksForCode(client)
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.isConnected }
        client.disconnect()

        client.connect(host: "127.0.0.1", port: try await relay.start())
        await eventually { client.isConnected }
        relay.cut(blocked: true)
        await eventually { isReconnecting(client) }
        // It has the same name, and it even trusts the phone.
        let impostor = Self.makeServer(host: host, trusting: server.pairing.trustedDevices)
        defer { impostor.stop() }
        relay.redirect(to: try await start(impostor))
        relay.unblock()
        await eventually { client.state == .disconnected }
        #expect(client.alert?.contains("a different device answered") == true)
        #expect(impostor.clients.isEmpty)
        try await expectNoMoreTries(relay)
    }

    @Test("A Mac that keeps dropping the phone before letting it in isn't tried forever")
    func dropsBeforeWelcome() async throws {
        struct Dropped: Error {}
        let mac = PairingHost(trustedDevices: TrustedDevices(defaults: nil))
        let accepted = Mutex(0)
        let (ports, continuation) = AsyncStream.makeStream(of: UInt16.self)
        let communicator = Communicator(serviceType: Clickboard.serviceType, name: "Broken Mac")
        let listener = Task {
            try await communicator.host(advertise: false, onStateChange: {
                if case .ready(let port?) = $0 { continuation.yield(port) }
            }, handler: { connection in
                let number = accepted.withLock { $0 += 1; return $0 }
                try await mac.admit(connection)
                // The phone says what the connection is for.
                _ = try await connection.receive()
                if number == 1 {
                    try await connection.send(.clickboard(ServerMessage.welcome(installedApps: [])))
                    // Waits until the phone has read the welcome and answered.
                    _ = try await connection.receive()
                }
                throw Dropped()
            })
        }
        defer { listener.cancel() }
        var iterator = ports.makeAsyncIterator()
        client.connect(host: "127.0.0.1", port: try #require(await iterator.next()))
        await eventuallyAsksForCode(client)
        client.pairing.submit(mac.requests.first?.code ?? "")
        await eventually { client.isConnected }
        client.send(.type(text: "go"))
        await eventually { client.state == .disconnected }
        #expect(client.alert == "The connection to Broken Mac was lost.")
        // On a busy computer, a try can also run out of time.
        #expect((4...6).contains(accepted.withLock { $0 }))
    }
}
