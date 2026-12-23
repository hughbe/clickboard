@testable import ClickboardServer
@testable import ClickboardKit
import Communicate
import Foundation
import Testing

@MainActor
@Suite("One task on a connection of its own", .serialized, .timeLimit(.minutes(1)))
struct MacTaskTests {
    let host = RecordingHost()
    let server: RemoteServer
    let client: RemoteClient
    let phone = DeviceIdentity()
    let trustedMacs = TrustedDevices(defaults: nil)
    let folder = URL.temporaryDirectory.appending(path: "ClickboardTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        server = RemoteServer(name: "Test Mac", identity: DeviceIdentity(), host: host, trustedDevices: TrustedDevices(defaults: nil), advertise: false)
        client = RemoteClient(name: "Phone", identity: { [phone] in phone }, trustedMacs: trustedMacs, defaults: nil)
        for folder in [folder, host.filesFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    /// Pairs the phone and leaves the remote connected.
    private func connect() async throws {
        server.start()
        await eventually { server.listeningPort != nil }
        client.connect(host: "127.0.0.1", port: try #require(server.listeningPort))
        await eventuallyAsksForCode(client)
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.isConnected && !client.status.runningApps.isEmpty }
    }

    private func cleanUp() {
        for folder in [folder, host.filesFolder] { try? FileManager.default.removeItem(at: folder) }
    }

    private func makeFile(_ name: String, size: Int) throws -> (url: URL, data: Data) {
        let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        let url = folder.appending(path: name)
        try data.write(to: url)
        return (url, data)
    }

    private var savedFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: host.filesFolder.path)) ?? []).sorted()
    }

    private let copy = CustomButton(title: "Copy", steps: [.shortcut(key: .character("c"), modifiers: [.command])])

    @Test("A button runs while the remote stays connected")
    func runsBesideRemote() async throws {
        defer { cleanUp() }
        try await connect()
        host.currentStatus.canControlInput = true
        let remote = try #require(server.clients.first?.id)
        let task = try await client.openTask()
        try await task.run(copy)
        #expect(host.commands == [.key(.character("c"), modifiers: [.command])])
        #expect(task.isOpen)
        await task.close()
        #expect(!task.isOpen)
        #expect(client.isConnected)
        #expect(server.clients.map(\.id) == [remote])
    }

    @Test("A button for one app does nothing while another is in front")
    func checksFrontApp() async throws {
        defer { cleanUp() }
        try await connect()
        host.currentStatus.canControlInput = true
        var button = copy
        button.onlyIn = InstalledApp(bundleID: "us.zoom.xos", name: "Zoom")
        let task = try await client.openTask()
        await #expect(throws: MacTaskError("Zoom isn’t in front on the Mac, so the button did nothing.")) { try await task.run(button) }
        #expect(host.commands.isEmpty)
        host.currentStatus.runningApps = [RunningApp(processID: 11, bundleID: "us.zoom.xos", name: "zoom.us", isActive: true)]
        try await task.run(button)
        #expect(host.commands.count == 1)
        await task.close()
    }

    @Test("Steps that take too long are stopped when the task closes")
    func timesOut() async throws {
        defer { cleanUp() }
        try await connect()
        host.currentStatus.canControlInput = true
        let slow = CustomButton(title: "Slow", steps: [.wait(seconds: 1.5), .shortcut(key: .character("c"), modifiers: [])])
        let task = try await client.openTask()
        await #expect(throws: MacTaskError("“Slow” took too long, so the Mac stopped before its remaining steps.")) {
            try await task.run(slow, timeout: .milliseconds(200))
        }
        await task.close()
        try await Task.sleep(for: .seconds(2))
        #expect(host.commands.isEmpty)
    }

    @Test("A Mac that forgot the phone isn't asked for a code")
    func needsPairing() async throws {
        defer { cleanUp() }
        try await connect()
        let mac = try #require(client.state.mac)
        let port = try #require(server.listeningPort)
        server.forget(try #require(server.pairing.trustedDevices.all.first))
        let communicator = Communicator(serviceType: Clickboard.serviceType, name: "Phone", identity: phone, maximumMessageSize: Clickboard.maximumMessageSize)
        await #expect(throws: MacTaskError(final: "Test Mac no longer recognizes this device. Open Clickboard and connect to it to pair again.")) {
            try await MacTask.open(to: mac, trustedMacs: trustedMacs) { communicator.connect(host: "127.0.0.1", port: port) }
        }
    }

    @Test("Another device at the Mac's address is turned down")
    func checksIdentity() async throws {
        defer { cleanUp() }
        try await connect()
        let port = try #require(server.listeningPort)
        let other = TrustedDevice(identity: DeviceIdentity().publicIdentity, name: "Studio")
        let communicator = Communicator(serviceType: Clickboard.serviceType, name: "Phone", identity: phone, maximumMessageSize: Clickboard.maximumMessageSize)
        await #expect(throws: MacTaskError("A different device answered instead of Studio.")) {
            try await MacTask.open(to: other, trustedMacs: trustedMacs) { communicator.connect(host: "127.0.0.1", port: port) }
        }
    }

    @Test("A web link opens on the Mac while the remote stays connected")
    func opensLink() async throws {
        defer { cleanUp() }
        try await connect()
        let link = try #require(URL(string: "https://example.com/caf%C3%A9?q=a%20b#part"))
        let task = try await client.openTask()
        try await task.open(link)
        #expect(host.commands == [.openLink(url: link, id: 1)])
        await task.close()
        #expect(client.isConnected)
    }

    @Test("Links that aren't to the web are refused", arguments: [
        "file:///Applications/Calculator.app", "mailto:someone@example.com", "x-apple.systempreferences:", "javascript:alert(1)", "https://", "example.com",
    ])
    func refusesOtherLinks(link: String) async throws {
        defer { cleanUp() }
        try await connect()
        let task = try await client.openTask()
        await #expect(throws: MacTaskError("Clickboard can open only web links on the Mac.")) {
            try await task.open(try #require(URL(string: link)))
        }
        #expect(host.commands.isEmpty)
        await task.close()
    }

    @Test("Files arrive whole, and never replace one another", arguments: [0, 1, 1 << 20, 3 << 20 + 7])
    func sendsFiles(size: Int) async throws {
        defer { cleanUp() }
        try await connect()
        let file = try makeFile("photo.heic", size: size)
        let task = try await client.openTask()
        var last = 0.0
        for _ in 0..<2 { try await task.send(fileAt: file.url) { last = $0 } }
        await task.close()
        #expect(savedFiles == ["photo 2.heic", "photo.heic"])
        for name in savedFiles {
            #expect(try Data(contentsOf: host.filesFolder.appending(path: name)) == file.data)
        }
        #expect(last == (size == 0 ? 0 : 1))
        let values = try host.filesFolder.appending(path: "photo.heic").resourceValues(forKeys: [.quarantinePropertiesKey])
        #expect(values.quarantineProperties != nil)
    }

    @Test("A folder that can't be written to is reported, and the next file still works")
    func reportsFailure() async throws {
        defer { cleanUp() }
        try await connect()
        let file = try makeFile("film.mov", size: 5 << 20)
        try FileManager.default.removeItem(at: host.filesFolder)
        let task = try await client.openTask()
        await #expect(throws: MacTaskError.self) { try await task.send(fileAt: file.url) }
        try FileManager.default.createDirectory(at: host.filesFolder, withIntermediateDirectories: true)
        try await task.send(fileAt: file.url)
        #expect(savedFiles == ["film.mov"])
        await task.close()
    }

    @Test("A file that doesn't fit is refused before it is sent")
    func refusesHugeFile() async throws {
        #expect(throws: MacTaskError.self) { try FileReceiver(name: "a", size: .max, on: .mac) }
        #expect(throws: MacTaskError.self) { try FileReceiver(name: "a", size: -1, on: .mac) }
    }

    @Test("Names can't leave the folder or hide the file", arguments: [
        ("../../evil.sh", "evil.sh"), (".zshrc", "zshrc"), ("..", "File"), ("", "File"), ("a/b\\c.txt", "c.txt"),
    ])
    func cleansNames(name: String, expected: String) async throws {
        defer { cleanUp() }
        let receiver = try FileReceiver(name: name, size: 2, on: .mac)
        try await receiver.append(Data("hi".utf8))
        let url = try await receiver.save(in: host.filesFolder)
        #expect(url.lastPathComponent == expected)
        #expect(savedFiles == [expected])
    }

    @Test("More bytes than were announced are refused")
    func refusesExtraBytes() async throws {
        let receiver = try FileReceiver(name: "a", size: 2, on: .mac)
        await #expect(throws: MacTaskError.self) { try await receiver.append(Data("abc".utf8)) }
        await receiver.discard()
    }

    @Test("Nothing is saved when the phone stops halfway")
    func discardsPartialFile() async throws {
        defer { cleanUp() }
        try await connect()
        let file = try makeFile("film.mov", size: 8 << 20)
        let task = try await client.openTask()
        let sending = Task {
            try await task.send(fileAt: file.url) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await sending.value }
        await task.close()
        try await Task.sleep(for: .milliseconds(200))
        #expect(savedFiles.isEmpty)
        #expect(client.isConnected)
    }

    @Test("The address of a Mac is remembered only for that Mac")
    func savesAddress() throws {
        let suite = "ClickboardTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SavedAddress(from: defaults) == nil)
        let address = SavedAddress(mac: DeviceIdentity().publicIdentity, host: "10.0.0.2", port: 5000)
        address.save(in: defaults)
        #expect(SavedAddress(from: defaults) == address)
    }
}

@Suite("Button backups")
struct ButtonBackupTests {
    private let button = CustomButton(title: "Copy", symbol: "doc", steps: [.shortcut(key: .character("c"), modifiers: [.command])])

    @Test("A backup brings back the same buttons")
    func roundTrip() throws {
        let backup = ButtonBackup(CustomButtons(CustomButton.suggestions))
        #expect(try ButtonBackup(contentsOf: backup.data) == backup)
    }

    @Test("Restoring changes a button back, and keeps the others")
    func restores() {
        let backup = ButtonBackup(CustomButtons([button]))
        var changed = button
        changed.title = "Changed"
        let other = CustomButton(title: "Other", steps: button.steps)
        var buttons = CustomButtons([changed, other])
        buttons.restore(backup)
        #expect(buttons.all == [button, other])
        var empty = CustomButtons()
        empty.restore(backup)
        #expect(empty.all == [button])
    }

    @Test("Other files are refused", arguments: ["", "[]", "{}", #"{"clickboardButtons":[]}"#, #"{"clickboardButtons":[{"title":"x"}]}"#])
    func refusesOtherFiles(text: String) {
        #expect(throws: MacTaskError.self) { try ButtonBackup(contentsOf: Data(text.utf8)) }
    }

    @Test("A symbol that this version doesn't have becomes a star")
    func replacesUnknownSymbol() throws {
        var unknown = button
        unknown.symbol = "from.the.future"
        let backup = try ButtonBackup(contentsOf: ButtonBackup(CustomButtons([unknown])).data)
        #expect(backup.buttons.map(\.symbol) == ["star"])
    }
}
