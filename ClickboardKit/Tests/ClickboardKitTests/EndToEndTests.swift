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
    /// Called when a command opens an app.
    var onOpen: ((String) -> Void)?
    /// How many times moving a window fails because the app has none yet.
    var missingWindows = 0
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
        if case .window = command, missingWindows > 0 {
            missingWindows -= 1
            throw NoWindowError()
        }
        commands.append(command)
        if case .openApp(let bundleID) = command { onOpen?(bundleID) }
        if case .setVolume(let volume) = command {
            currentStatus.volume = volume
            listeners.forEach { $0.yield() }
        }
    }

    /// Where phones are told that this Mac can be woken.
    var wakeInterfaces: [WakeDetails.Interface] = []
    var isWakeAllowed: Bool? = true

    func wakeDetails(port: UInt16) async -> WakeDetails? {
        wakeInterfaces.isEmpty ? nil : WakeDetails(interfaces: wakeInterfaces, port: port, isAllowed: isWakeAllowed)
    }

    /// What is on the clipboard, or why it can't be read.
    var clipboardContents: Result<ClipboardItem, ClipboardError> = .success(ClipboardItem(.text("From the Mac")))
    /// Whether ``clipboard()`` waits, as it does while macOS asks the user.
    var isAskingUser = false

    func clipboard() async throws -> ClipboardItem {
        let contents = clipboardContents
        while isAskingUser { try await Task.sleep(for: .milliseconds(20)) }
        return try contents.get()
    }

    func setClipboard(_ item: ClipboardItem) throws {
        if case .link(let url) = item.content, url.scheme == "refused" { throw ClipboardError("The Mac couldn’t change its clipboard.") }
        clipboardContents = .success(item)
        commands.append(.setClipboard(item: item, id: 0))
    }

    func status() -> ServerStatus { currentStatus }

    var details = DeviceDetails(model: "MacBook", system: "macOS 26.0", battery: .init(percent: 60, isPluggedIn: false)) {
        didSet { listeners.forEach { $0.yield() } }
    }

    func deviceDetails() -> DeviceDetails { details }

    func installedApps() -> [InstalledApp] {
        [InstalledApp(bundleID: "com.apple.Safari", name: "Safari")]
    }

    func icon(forProcess processID: Int32) -> Data? {
        iconRequests.append(processID)
        return Data("icon \(processID)".utf8)
    }

    /// What ``captureScreen(_:withSound:)`` returns for each display.
    var onCapture: ((UInt32?) throws -> ScreenCapture)?
    /// Whether each call asked for sound.
    var soundRequests: [Bool] = []

    func captureScreen(_ display: UInt32?, withSound: Bool) async throws -> ScreenCapture {
        soundRequests.append(withSound)
        guard let onCapture else { throw HostError("The Mac has no display to show.") }
        return try onCapture(display)
    }

    /// A folder of its own for each host.
    let filesFolder = URL.temporaryDirectory.appending(path: "ClickboardTests-\(UUID().uuidString)", directoryHint: .isDirectory)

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

/// Waits until the Mac asks for a code. If it doesn't, the failure says what the phone was doing, because
/// a phone that gave up looks the same as one that is stuck.
@MainActor
func eventuallyAsksForCode(_ client: RemoteClient, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<250 {
        if client.pairing.request != nil { return }
        try? await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("No code was needed. The phone is \(client.state) and says: \(client.alert ?? "nothing")", sourceLocation: sourceLocation)
}

@MainActor
@Suite("Phone and Mac", .serialized, .timeLimit(.minutes(1)))
struct EndToEndTests {
    let host = RecordingHost()
    let server: RemoteServer
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()
    let trustedMacs = TrustedDevices(defaults: nil)

    init() {
        server = RemoteServer(name: "Test Mac", identity: mac, host: host, trustedDevices: TrustedDevices(defaults: nil), advertise: false)
    }

    private var pairedPhones: [TrustedDevice] { server.pairing.trustedDevices.all }

    /// A client with the identity and the trusted Macs of the same phone each time.
    func makeClient(name: String = "Phone") -> RemoteClient {
        RemoteClient(name: name, identity: { [phone] in phone }, trustedMacs: trustedMacs, defaults: nil)
    }

    /// Connects `client` and waits until it asks for a code.
    private func requestCode(_ client: RemoteClient, port: UInt16) async throws -> String {
        client.connect(host: "127.0.0.1", port: port)
        await eventuallyAsksForCode(client)
        return try #require(server.pairing.requests.first?.code)
    }

    private func wrongCode(insteadOf code: String) -> String {
        code == "000000" ? "111111" : "000000"
    }

    func startServer() async throws -> UInt16 {
        server.start()
        await eventually { server.listeningPort != nil }
        return try #require(server.listeningPort)
    }

    @Test("A phone pairs with a code, sends commands, and reconnects later without a code")
    func pairAndControl() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient(name: "Test iPhone")
        let code = try await requestCode(client, port: port)
        #expect(server.pairing.requests.first?.device.name == "Test iPhone")
        #expect(client.pairing.request?.device.name == "Test Mac")
        #expect(server.clients.isEmpty)

        client.pairing.submit(code)
        await eventually { client.isConnected }
        #expect(client.installedApps.map(\.name) == ["Safari"])
        await eventually { client.status.runningApps.first?.name == "Notes" }
        #expect(client.state.name == "Test Mac")
        #expect(server.pairing.requests.isEmpty)
        #expect(pairedPhones.map(\.name) == ["Test iPhone"])
        #expect(server.clients.map(\.name) == ["Test iPhone"])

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
        #expect(server.pairing.requests.isEmpty && again.pairing.request == nil)
        again.disconnect()
    }

    @Test("Wrong codes count down, and the Mac hangs up after the last one")
    func wrongCodes() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient(name: "Guesser")
        let wrong = wrongCode(insteadOf: try await requestCode(client, port: port))
        for left in [2, 1] {
            client.pairing.submit(wrong)
            await eventually { client.pairing.request?.attemptsLeft == left }
        }
        client.pairing.submit(wrong)
        await eventually { client.state == .disconnected }
        #expect(client.alert?.contains("too many times") == true)
        #expect(client.pairing.request == nil)
        #expect(pairedPhones.isEmpty && trustedMacs.all.isEmpty)
        await eventually { server.pairing.requests.isEmpty }
    }

    @Test("Cancelling takes the code off the Mac and shows no alert, and declining shows one")
    func givingUp() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = makeClient()
        _ = try await requestCode(client, port: port)
        client.pairing.cancel()
        await eventually { client.state == .disconnected && server.pairing.requests.isEmpty }
        #expect(client.alert == nil)

        _ = try await requestCode(client, port: port)
        client.disconnect()
        #expect(client.pairing.request == nil)
        await eventually { server.pairing.requests.isEmpty }
        #expect(client.alert == nil)

        _ = try await requestCode(client, port: port)
        server.pairing.decline(try #require(server.pairing.requests.first))
        await eventually { client.state == .disconnected }
        #expect(client.alert == "127.0.0.1 didn’t allow this device to connect.")
        #expect(client.pairing.request == nil)
    }

    @Test("A phone that the Mac forgot must pair again, and so must a Mac that the phone forgot")
    func forgottenDevice() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = await pairedClient(port: port)
        client.disconnect()
        await eventually { server.clients.isEmpty }
        server.forget(try #require(pairedPhones.first))
        client.pairing.submit(try await requestCode(client, port: port))
        await eventually { client.isConnected }
        #expect(pairedPhones.count == 1 && trustedMacs.all.count == 1)

        guard case .connected(let mac) = client.state else { return }
        client.forget(mac)
        #expect(client.state == .disconnected && trustedMacs.all.isEmpty)
        await eventually { server.clients.isEmpty }
        client.pairing.submit(try await requestCode(client, port: port))
        await eventually { client.isConnected }
        #expect(pairedPhones.count == 1)
        client.disconnect()
    }

    @Test("The phone can forget a Mac that it isn't connected to, and the change is saved")
    func forgetAbsentMac() async throws {
        let suite = "ClickboardTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let macs = TrustedDevices(defaults: defaults)
        func mac(_ name: String, pairedAt: Double, lastConnectedAt: Double?) -> TrustedDevice {
            TrustedDevice(
                identity: DeviceIdentity().publicIdentity, name: name, pairedAt: Date(timeIntervalSince1970: pairedAt),
                lastConnectedAt: lastConnectedAt.map(Date.init(timeIntervalSince1970:))
            )
        }
        let old = macs.add(mac("Mac", pairedAt: 100, lastConnectedAt: 200))
        macs.add(mac("Never used", pairedAt: 300, lastConnectedAt: nil))
        // The same name as the old one.
        macs.add(mac("Mac", pairedAt: 50, lastConnectedAt: 400))
        #expect(macs.mostRecentFirst.map(\.pairedAt.timeIntervalSince1970) == [50, 300, 100])

        let port = try await startServer()
        defer { server.stop() }
        let client = RemoteClient(name: "Phone", identity: { [phone = DeviceIdentity()] in phone }, trustedMacs: macs, defaults: nil)
        client.pairing.submit(try await requestCode(client, port: port))
        await eventually { client.isConnected }
        client.forget(old)
        #expect(client.isConnected)
        client.disconnect()
        #expect(!macs.contains(old.identity) && macs.all.count == 3)
        #expect(TrustedDevices(defaults: defaults).all.map(\.identity) == macs.all.map(\.identity))
    }

    @Test("Forgetting a connected phone disconnects it and leaves the server running")
    func forgetWhileConnected() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let client = await pairedClient(port: port)
        client.send(.mouse(button: .left, action: .press))
        await eventually { host.commands.count == 1 }

        server.forget(try #require(pairedPhones.first))
        await eventually { !client.isConnected }
        // The button the phone was holding is released.
        await eventually { host.commands.last == .mouse(button: .left, action: .release) }
        await eventually { server.clients.isEmpty }

        _ = try await requestCode(client, port: port)
        client.disconnect()
    }

    @Test("Commands from a phone that hasn't paired are refused")
    func unpairedCommands() async throws {
        let port = try await startServer()
        defer { server.stop() }

        let connection = Communicator(serviceType: Clickboard.serviceType, name: "Intruder").connect(host: "127.0.0.1", port: port)
        try await connection.send(.clickboard(RemoteCommand.type(text: "rm -rf")))
        // The server says that the phone has to pair, and hangs up without carrying out the command.
        await #expect(throws: ProtocolError.unexpectedPairing) { try await connection.receive() }
        #expect(await connection.finish() == false)
        #expect(host.commands.isEmpty)
    }

    /// Connects a new phone and pairs it.
    func pairedClient(port: UInt16) async -> RemoteClient {
        let client = makeClient()
        client.connect(host: "127.0.0.1", port: port)
        await eventuallyAsksForCode(client)
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.isConnected }
        return client
    }

    @Test("A phone with another identity needs a code, even with a paired phone's name")
    func impostorPhone() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        client.disconnect()
        await eventually { server.clients.isEmpty }

        // It claims to know the Mac, so it asks to be let in without a code.
        let impostor = RemoteClient(name: "Phone", identity: { DeviceIdentity() }, trustedMacs: trustedMacs, defaults: nil)
        _ = try await requestCode(impostor, port: port)
        impostor.send(.type(text: "no"))
        #expect(server.clients.isEmpty && host.commands.isEmpty)
        impostor.disconnect()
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
            try await communicator.host(advertise: false, onStateChange: {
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
            while try await connection.receive() != nil {
                Issue.record("The phone sent a message.")
            }
        } body: { port in
            let client = makeClient()
            client.connect(host: "127.0.0.1", port: port)
            client.send(.type(text: "secret"))
            await eventually { client.state == .disconnected }
            #expect(client.alert?.contains("may not be your Mac") == true)
            #expect(trustedMacs.all.isEmpty)
        }
    }

    @Test("Only a few phones can wait for a code at once")
    func manyRequests() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let clients = (0..<5).map { RemoteClient(name: "Phone \($0)", identity: { DeviceIdentity() }, trustedMacs: TrustedDevices(defaults: nil), defaults: nil) }
        for client in clients { client.connect(host: "127.0.0.1", port: port) }
        await eventually { clients.count { $0.alert?.contains("isn’t accepting new devices") == true } == 2 }
        #expect(server.pairing.requests.count == 3)
        for client in clients { client.disconnect() }
        await eventually { server.pairing.requests.isEmpty }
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
        outbox.enqueue(.moveBy(dx: 1, dy: 2))
        outbox.enqueue(.moveBy(dx: 3, dy: -1))
        outbox.enqueue(.mouse(button: .left, action: .press))
        outbox.enqueue(.moveBy(dx: 5, dy: 5))
        outbox.enqueue(.scroll(dx: 0, dy: 1))
        outbox.enqueue(.scroll(dx: 0, dy: 2))
        outbox.enqueue(.setVolume(0.2))
        outbox.enqueue(.setVolume(0.3))
        #expect(outbox.queued == [
            .moveBy(dx: 4, dy: 1),
            .mouse(button: .left, action: .press),
            .moveBy(dx: 5, dy: 5),
            .scroll(dx: 0, dy: 3),
            .setVolume(0.3),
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
