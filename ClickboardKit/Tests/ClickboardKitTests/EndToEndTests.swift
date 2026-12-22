import Carbon.HIToolbox
@testable import ClickboardServer
@testable import ClickboardKit
import Communicate
import Foundation
import Testing

/// A host that records the commands it is asked to carry out.
@MainActor
final class RecordingHost: HostController {
    var commands: [RemoteCommand] = []
    var currentStatus = ServerStatus(volume: 0.5, isMuted: false, runningApps: [RunningApp(processID: 10, bundleID: "com.example.notes", name: "Notes")])
    var iconRequests: [Int32] = []
    private var listeners: [AsyncStream<Void>.Continuation] = []

    func changeStatus(_ change: (inout ServerStatus) -> Void) {
        change(&currentStatus)
        listeners.forEach { $0.yield() }
    }

    func perform(_ command: RemoteCommand) async throws {
        if case .openApp("missing") = command {
            throw HostError("That app is no longer installed on this Mac.")
        }
        if case .openApp("slow") = command {
            try await Task.sleep(for: .seconds(2))
        }
        commands.append(command)
        if case .setVolume(let volume) = command {
            currentStatus.volume = volume
            listeners.forEach { $0.yield() }
        }
    }

    func status() -> ServerStatus { currentStatus }

    func installedApps() -> [InstalledApp] {
        [InstalledApp(bundleID: "com.apple.Safari", name: "Safari")]
    }

    func icon(forProcess processID: Int32) -> Data? {
        iconRequests.append(processID)
        return Data("icon \(processID)".utf8)
    }

    func statusChanges() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        listeners.append(continuation)
        return stream
    }
}

/// Waits until `condition` is true, checking every 20 ms for up to five seconds.
@MainActor
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<250 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("The condition never became true.", sourceLocation: sourceLocation)
}

@MainActor
@Suite("Phone and Mac", .serialized, .timeLimit(.minutes(1)))
struct EndToEndTests {
    let host = RecordingHost()
    let pairing = PairingStore(defaults: UserDefaults(suiteName: "ClickboardTests-\(UUID())")!)
    let server: RemoteServer
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()
    let trustedMacs = Self.noMacs()

    init() {
        server = RemoteServer(name: "Test Mac", identity: mac, host: host, pairing: pairing, advertise: false)
    }

    private static func noMacs() -> TrustedMacs {
        TrustedMacs(defaults: UserDefaults(suiteName: "ClickboardTests-\(UUID())")!)
    }

    /// A client with the identity and the trusted Macs of the same phone each time.
    private func makeClient(name: String = "Phone") -> RemoteClient {
        RemoteClient(name: name, identity: { [phone] in phone }, trustedMacs: trustedMacs)
    }

    /// Connects `client` and waits until the Mac shows a code.
    private func requestCode(_ client: RemoteClient, port: UInt16) async throws -> String {
        client.connect(host: "127.0.0.1", port: port)
        await eventually { if case .pairing = client.state { true } else { false } }
        return try #require(server.pairingRequests.first?.code)
    }

    private func wrongCode(insteadOf code: String) -> String {
        code == "000000" ? "111111" : "000000"
    }

    private func startServer() async throws -> UInt16 {
        server.start()
        await eventually { server.listeningPort != nil }
        return try #require(server.listeningPort)
    }

    @Test("A phone pairs with a code, sends commands, and reconnects later without a code")
    func pairAndControl() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient(name: "Test iPhone")
        client.connect(host: "127.0.0.1", port: port)
        await eventually { if case .pairing = client.state { true } else { false } }
        let request = try #require(server.pairingRequests.first)
        #expect(request.deviceName == "Test iPhone")

        client.pair(code: request.code)
        await eventually { client.isConnected }
        #expect(client.installedApps.map(\.name) == ["Safari"])
        await eventually { client.status.runningApps.first?.name == "Notes" }
        #expect(server.pairingRequests.isEmpty)
        #expect(pairing.devices.map(\.name) == ["Test iPhone"])

        client.send(.mouse(button: .left, action: .click))
        client.send(.type(text: "Hello"))
        client.send(.setVolume(0.8))
        await eventually { host.commands.count == 3 }
        #expect(host.commands == [.mouse(button: .left, action: .click), .type(text: "Hello"), .setVolume(0.8)])
        await eventually { client.status.volume == 0.8 }

        client.send(.openApp(bundleID: "missing"))
        await eventually { client.alert != nil }
        #expect(client.alert == "That app is no longer installed on this Mac.")

        client.disconnect()
        await eventually { server.clients.isEmpty }

        // Its identity lets the phone back in without a code.
        let again = makeClient(name: "Test iPhone")
        again.connect(host: "127.0.0.1", port: port)
        await eventually { again.isConnected }
        #expect(server.pairingRequests.isEmpty)
        again.disconnect()
    }

    @Test("Wrong codes count down, and the Mac hangs up after the last one")
    func wrongCodes() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient(name: "Guesser")
        client.connect(host: "127.0.0.1", port: port)
        await eventually { !server.pairingRequests.isEmpty }
        let code = try #require(server.pairingRequests.first?.code)
        let wrong = wrongCode(insteadOf: code)

        client.pair(code: wrong)
        await eventually { if case .pairing(_, attemptsLeft: 2) = client.state { true } else { false } }
        client.pair(code: wrong)
        await eventually { if case .pairing(_, attemptsLeft: 1) = client.state { true } else { false } }
        client.pair(code: wrong)
        await eventually { client.state == .disconnected }
        #expect(client.alert?.contains("too many times") == true)
        #expect(pairing.devices.isEmpty)
        await eventually { server.clients.isEmpty }
    }

    @Test("A phone that the Mac forgot must pair again")
    func forgottenDevice() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient()
        client.connect(host: "127.0.0.1", port: port)
        await eventually { !server.pairingRequests.isEmpty }
        client.pair(code: server.pairingRequests[0].code)
        await eventually { client.isConnected }
        client.disconnect()
        await eventually { server.clients.isEmpty }

        pairing.remove(pairing.devices[0])
        client.connect(host: "127.0.0.1", port: port)
        await eventually { if case .pairing = client.state { true } else { false } }
        client.disconnect()
    }

    @Test("Forgetting a connected phone disconnects it and leaves the server running")
    func forgetWhileConnected() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient()
        client.connect(host: "127.0.0.1", port: port)
        await eventually { !server.pairingRequests.isEmpty }
        client.pair(code: server.pairingRequests[0].code)
        await eventually { client.isConnected }

        client.send(.mouse(button: .left, action: .press))
        await eventually { host.commands.count == 1 }

        server.forget(pairing.devices[0])
        await eventually { !client.isConnected }
        // The button the phone was holding is released.
        await eventually { host.commands.last == .mouse(button: .left, action: .release) }
        await eventually { server.clients.isEmpty }

        client.connect(host: "127.0.0.1", port: port)
        await eventually { if case .pairing = client.state { true } else { false } }
        client.disconnect()
    }

    @Test("Commands from a phone that hasn't paired are refused")
    func unpairedCommands() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let connection = Communicator(serviceType: Clickboard.serviceType, name: "Intruder").connect(host: "127.0.0.1", port: port)
        try await connection.send(.clickboard(ClientMessage.command(.type(text: "rm -rf"))))
        // The server hangs up without carrying out the command.
        while let message = try await connection.receive() {
            _ = message
        }
        #expect(host.commands.isEmpty)
    }

    /// Connects a new phone and pairs it.
    private func pairedClient(port: UInt16) async -> RemoteClient {
        let client = makeClient()
        client.connect(host: "127.0.0.1", port: port)
        await eventually { !server.pairingRequests.isEmpty }
        client.pair(code: server.pairingRequests.first?.code ?? "")
        await eventually { client.isConnected }
        return client
    }

    @Test("The Mac stops pairing after many wrong codes, however often the phone reconnects")
    func guessing() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient(name: "Guesser")
        var wrongCodes = 0
        while wrongCodes < RemoteServer.wrongCodeLimit {
            client.connect(host: "127.0.0.1", port: port)
            await eventually { if case .pairing = client.state { true } else { false } }
            let code = try #require(server.pairingRequests.first?.code)
            for attempt in 1...RemoteServer.pairingAttempts {
                client.pair(code: wrongCode(insteadOf: code))
                await eventually {
                    if case .pairing(_, attemptsLeft: RemoteServer.pairingAttempts - attempt) = client.state { true } else { client.state == .disconnected }
                }
            }
            wrongCodes += RemoteServer.pairingAttempts
            await eventually { client.state == .disconnected && server.clients.isEmpty }
        }
        client.connect(host: "127.0.0.1", port: port)
        await eventually { client.alert?.contains("isn’t accepting new devices") == true }
        #expect(client.state == .disconnected)
        #expect(server.pairingRequests.isEmpty)
    }

    @Test("Starting many checks without finishing them uses up the attempts too")
    func abandonedChecks() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let connection = Communicator(serviceType: Clickboard.serviceType, name: "Guesser").connect(host: "127.0.0.1", port: port)
        try await connection.send(.clickboard(ClientMessage.requestPairing))
        for _ in 0...RemoteServer.pairingAttempts {
            let exchange = try await connection.codeExchange(code: "000000", role: .typesCode)
            try await connection.send(.clickboard(ClientMessage.pairingShare(value: exchange.share)))
        }
        var shares = 0
        while let message = try await connection.receive() {
            if case .pairingShare = try message.decode(ServerMessage.self) { shares += 1 }
        }
        #expect(shares == RemoteServer.pairingAttempts)
        await eventually { server.clients.isEmpty }
    }

    @Test("A phone with another identity can't resume, even with a paired phone's name")
    func impostorPhone() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        client.disconnect()
        await eventually { server.clients.isEmpty }

        let connection = Communicator(serviceType: Clickboard.serviceType, name: "Phone").connect(host: "127.0.0.1", port: port)
        try await connection.send(.clickboard(ClientMessage.resume))
        let reply = try #require(try await connection.receive()).decode(ServerMessage.self)
        #expect(reply == .pairingRequired)
        try await connection.send(.clickboard(ClientMessage.command(.type(text: "no"))))
        while try await connection.receive() != nil {}
        #expect(host.commands.isEmpty)
    }

    /// Runs a server that isn't Clickboard's while `body` runs, and passes it the port.
    private func withRogueMac(
        identity: DeviceIdentity = DeviceIdentity(),
        handler: @escaping @Sendable (Connection) async throws -> Void,
        body: (UInt16) async throws -> Void
    ) async throws {
        let (ports, continuation) = AsyncStream.makeStream(of: UInt16.self)
        let communicator = Communicator(serviceType: Clickboard.serviceType, name: "Test Mac", identity: identity)
        let listener = Task {
            try await communicator.publish(advertise: false, onStateChange: {
                if case .ready(let port?) = $0 { continuation.yield(port) }
            }, handler: handler)
        }
        defer { listener.cancel() }
        for await port in ports {
            try await body(port)
            return
        }
    }

    @Test("A Mac that skips pairing isn't trusted, so nothing the user types is sent to it")
    func rogueWelcome() async throws {
        try await withRogueMac { connection in
            try await connection.send(.clickboard(ServerMessage.welcome(installedApps: [])))
            try await connection.send(.clickboard(ServerMessage.paired(proof: Data(count: 32))))
            try await connection.send(.clickboard(ServerMessage.welcome(installedApps: [])))
            while let message = try await connection.receive() {
                #expect(try message.decode(ClientMessage.self) == .requestPairing)
            }
        } body: { port in
            let client = makeClient()
            client.connect(host: "127.0.0.1", port: port)
            try await Task.sleep(for: .milliseconds(500))
            #expect(!client.isConnected)
            client.send(.type(text: "secret"))
            client.disconnect()
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    @Test("A Mac that accepts any code is caught, because it can't prove that it knows the code")
    func rogueAcceptsAnyCode() async throws {
        let rogue = DeviceIdentity()
        try await withRogueMac(identity: rogue) { connection in
            while let message = try await connection.receive() {
                switch try message.decode(ClientMessage.self) {
                case .requestPairing:
                    try await connection.send(.clickboard(ServerMessage.pairingRequired))
                case .pairingShare:
                    let guess = try await connection.codeExchange(code: "999999", role: .showsCode)
                    try await connection.send(.clickboard(ServerMessage.pairingShare(value: guess.share)))
                case .pairingProof(let value):
                    // Echoing the phone's proof is the best it can do.
                    try await connection.send(.clickboard(ServerMessage.paired(proof: value)))
                    try await connection.send(.clickboard(ServerMessage.welcome(installedApps: [])))
                default: Issue.record("The phone sent \(message)")
                }
            }
        } body: { port in
            let client = makeClient()
            client.connect(host: "127.0.0.1", port: port)
            await eventually { if case .pairing = client.state { true } else { false } }
            client.pair(code: "123456")
            await eventually { client.state == .disconnected }
            #expect(client.alert?.contains("may not be your Mac") == true)
            #expect(!trustedMacs.contains(rogue.publicIdentity))
        }
    }

    @Test("The phone stops after three wrong codes, even if the Mac asks for more")
    func rogueKeepsAsking() async throws {
        try await withRogueMac { connection in
            while let message = try await connection.receive() {
                switch try message.decode(ClientMessage.self) {
                case .requestPairing: try await connection.send(.clickboard(ServerMessage.pairingRequired))
                case .pairingShare: try await connection.send(.clickboard(ServerMessage.pairingFailed(attemptsLeft: 99)))
                default: break
                }
            }
        } body: { port in
            let client = makeClient()
            client.connect(host: "127.0.0.1", port: port)
            for left in [2, 1] {
                await eventually { if case .pairing = client.state { true } else { false } }
                client.pair(code: "123456")
                await eventually { if case .pairing(_, attemptsLeft: left) = client.state { true } else { false } }
            }
            client.pair(code: "123456")
            await eventually { client.state == .disconnected }
            #expect(client.alert?.contains("too many times") == true)
        }
    }

    @Test("A device between the phone and the Mac can't pair with either of them")
    func machineInTheMiddle() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let attacker = DeviceIdentity()
        try await withRogueMac(identity: attacker) { victim in
            let onward = Communicator(serviceType: Clickboard.serviceType, name: "Phone", identity: attacker).connect(host: "127.0.0.1", port: port)
            try await withThrowingTaskGroup { group in
                group.addTask { while let message = try await victim.receive() { try await onward.send(message) } }
                group.addTask { while let message = try await onward.receive() { try await victim.send(message) } }
                try await group.next()
                group.cancelAll()
            }
        } body: { rogue in
            let client = makeClient()
            // The user reads the right code from the real Mac and types it.
            let code = try await requestCode(client, port: rogue)
            client.pair(code: code)
            await eventually { if case .pairing(_, attemptsLeft: 2) = client.state { true } else { false } }
            #expect(pairing.devices.isEmpty)
            #expect(!trustedMacs.contains(attacker.publicIdentity))
            client.disconnect()
        }
    }

    @Test("Pairing again replaces the earlier pairing")
    func pairingTwice() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        client.disconnect()
        await eventually { server.clients.isEmpty }
        trustedMacs.remove(mac.publicIdentity)
        client.pair(code: try await requestCode(client, port: port))
        await eventually { client.isConnected }
        #expect(pairing.devices.count == 1)
        client.disconnect()
    }

    @Test("Only a few phones can wait for a code at once")
    func manyRequests() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let clients = (0..<5).map { RemoteClient(name: "Phone \($0)", identity: { DeviceIdentity() }, trustedMacs: Self.noMacs()) }
        for client in clients { client.connect(host: "127.0.0.1", port: port) }
        await eventually { clients.count { $0.alert != nil } == 2 }
        #expect(server.pairingRequests.count == RemoteServer.pairingRequestLimit)
        for client in clients { client.disconnect() }
        await eventually { server.clients.isEmpty }
    }

    @Test("Each app's icon is sent once, and icons of apps that quit are dropped")
    func icons() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        await eventually { client.appIcons == [10: Data("icon 10".utf8)] }

        host.changeStatus { $0.volume = 0.1 }
        await eventually { client.status.volume == 0.1 }
        host.changeStatus { $0.runningApps.append(RunningApp(processID: 11, bundleID: nil, name: "Mail")) }
        await eventually { client.appIcons.count == 2 }
        #expect(host.iconRequests == [10, 11])
        host.changeStatus { $0.runningApps.removeFirst() }
        await eventually { Set(client.appIcons.keys) == [11] }
        client.disconnect()
    }

    @Test("Commands queued just before disconnecting still arrive")
    func disconnectSendsQueue() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        for number in 0..<50 { client.send(.type(text: "\(number)")) }
        client.disconnect()
        await eventually { host.commands.count == 50 }
        #expect(host.commands.last == .type(text: "49"))
        await eventually { server.clients.isEmpty }
    }

    @Test("Turning the phone moves the Mac's pointer by the same angle, and a click lands after the movement")
    func airMouse() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        var airMouse = AirMouse()
        // Turn 30° to the right and back up by 10°, at the rate that a real phone reports.
        let hold = SimulatedPhone.Hold(raised: 25, rolled: 15)
        let across = SimulatedPhone.turn(hold, by: -30, around: [0, 0, 1], duration: 0.5)
        let up = SimulatedPhone.turn(hold, by: 10, around: hold.levelRight, duration: 0.5)
        for (offset, samples) in [(0.0, across), (100, up)] {
            for sample in samples {
                let reading = AirMouse.Reading(timestamp: offset + sample.time, rotationRate: sample.rotationRate, gravity: sample.gravity)
                let movement = airMouse.movement(for: reading, sensitivity: AirMouseTests.sensitivity)
                client.send(.moveBy(dx: movement.dx, dy: movement.dy))
                try await Task.sleep(for: .seconds(1.0 / 60))
            }
        }
        client.send(.mouse(button: .left, action: .click))
        await eventually { host.commands.last == .mouse(button: .left, action: .click) }

        var position = SIMD2<Double>.zero
        for case .moveBy(let dx, let dy) in host.commands { position += [dx, dy] }
        #expect(abs(position.x - 300) < 3)
        #expect(abs(position.y + 100) < 1)
        client.disconnect()
    }

    @Test("The pointer keeps moving while an app opens")
    func slowApp() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        client.send(.openApp(bundleID: "slow"))
        client.send(.moveBy(dx: 1, dy: 1))
        let start = ContinuousClock.now
        await eventually { !host.commands.isEmpty }
        #expect(host.commands == [.moveBy(dx: 1, dy: 1)])
        #expect(ContinuousClock.now - start < .seconds(1.5))
        client.disconnect()
    }

    @Test("A server that stops and starts again straight away keeps running")
    func restart() async throws {
        _ = try await startServer()
        server.stop()
        let port = try await startServer()
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.isRunning && server.listeningPort == port)
        let client = await pairedClient(port: port)
        client.disconnect()
        server.stop()
    }

}

@Suite("Outbox")
struct OutboxTests {
    @Test("Waiting pointer movements, scrolls and volume changes are merged; other messages keep their order")
    func merging() {
        let outbox = Outbox()
        outbox.enqueue(.command(.moveBy(dx: 1, dy: 2)))
        outbox.enqueue(.command(.moveBy(dx: 3, dy: -1)))
        outbox.enqueue(.command(.mouse(button: .left, action: .press)))
        outbox.enqueue(.command(.moveBy(dx: 5, dy: 5)))
        outbox.enqueue(.command(.scroll(dx: 0, dy: 1)))
        outbox.enqueue(.command(.scroll(dx: 0, dy: 2)))
        outbox.enqueue(.command(.setVolume(0.2)))
        outbox.enqueue(.command(.setVolume(0.3)))
        #expect(outbox.queued == [
            .command(.moveBy(dx: 4, dy: 1)),
            .command(.mouse(button: .left, action: .press)),
            .command(.moveBy(dx: 5, dy: 5)),
            .command(.scroll(dx: 0, dy: 3)),
            .command(.setVolume(0.3)),
        ])
    }
}

#if os(macOS)
@Suite("Key codes")
struct KeyCodeTests {
    @Test("Keys fall back to US keyboard positions")
    func codes() {
        #expect(KeyCodes.position(for: .returnKey, on: [:])?.code == 0x24)
        #expect(KeyCodes.position(for: .character("C"), on: [:])?.code == 0x08)
        #expect(KeyCodes.position(for: .function(12), on: [:])?.code == 0x6F)
        #expect(KeyCodes.position(for: .function(13), on: [:]) == nil)
        #expect(KeyCodes.position(for: .character("é"), on: [:]) == nil)
        #expect(KeyCodes.flags(for: [.command, .shift]) == [.maskCommand, .maskShift])
    }

    @MainActor
    private func layout(_ name: String) throws -> KeyCodes.Layout {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        return KeyCodes.layout(of: try #require(sources?.first))
    }

    @Test("Shortcuts use the key that types the character on the user's layout")
    @MainActor
    func layouts() throws {
        let us = try layout("US")
        #expect(KeyCodes.position(for: .character("a"), on: us) == KeyPosition(code: 0x00))
        #expect(KeyCodes.position(for: .character("+"), on: us) == KeyPosition(code: 0x18, needsShift: true))
        // On a French keyboard, "a" is where a US keyboard has "q".
        let french = try layout("French")
        #expect(KeyCodes.position(for: .character("a"), on: french) == KeyPosition(code: 0x0C))
        #expect(KeyCodes.position(for: .character("q"), on: french) == KeyPosition(code: 0x00))
        // A Greek keyboard has no Latin letters, so shortcuts use the US positions.
        let greek = try layout("Greek")
        #expect(KeyCodes.position(for: .character("c"), on: greek) == KeyPosition(code: 0x08))
    }

    @Test("Long text is split between characters, never inside one")
    func textChunks() {
        let text = String(repeating: "👩‍👩‍👧‍👦", count: 5) + "abc"
        let chunks = TextChunks.split(text)
        #expect(chunks.allSatisfy { $0.count <= 20 })
        #expect(chunks.map { String(decoding: $0, as: UTF16.self) }.joined() == text)
        #expect(chunks.allSatisfy { !String(decoding: $0, as: UTF16.self).contains("\u{FFFD}") })
        #expect(TextChunks.split("").isEmpty)
    }
}
#endif
