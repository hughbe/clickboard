@testable import ClickboardServer
@testable import ClickboardKit
import Communicate
import Foundation
import Testing

@MainActor
@Suite("Files from the Mac", .serialized, .timeLimit(.minutes(1)))
struct FileFromMacTests {
    let host = RecordingHost()
    let server: RemoteServer
    let client: RemoteClient
    let inbox: FileInbox
    let phone = DeviceIdentity()
    let folder = URL.temporaryDirectory.appending(path: "ClickboardTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var received: URL { folder.appending(path: "Received", directoryHint: .isDirectory) }

    init() throws {
        server = RemoteServer(name: "Test Mac", identity: DeviceIdentity(), host: host, trustedDevices: TrustedDevices(defaults: nil), advertise: false)
        inbox = FileInbox(folder: folder.appending(path: "Received", directoryHint: .isDirectory))
        client = RemoteClient(name: "Phone", identity: { [phone] in phone }, trustedMacs: TrustedDevices(defaults: nil), inbox: inbox, defaults: nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func connect(_ client: RemoteClient) async throws -> RemoteServer.Client {
        if !server.isRunning { server.start() }
        await eventually { server.listeningPort != nil }
        let others = server.clients.count
        client.connect(host: "127.0.0.1", port: try #require(server.listeningPort))
        await eventually { client.isConnected || client.pairing.request != nil }
        if !client.isConnected { client.pairing.submit(server.pairing.requests.first?.code ?? "") }
        await eventually { client.isConnected && server.clients.count == others + 1 }
        return try #require(server.clients.last)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private func makeFile(_ name: String, size: Int) throws -> (url: URL, data: Data) {
        // Making varied bytes for a large file takes too long.
        let data = size > 5 << 20 ? Data(count: size) : Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        let url = folder.appending(path: name)
        try data.write(to: url)
        return (url, data)
    }

    private var saved: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: received.path)) ?? []).sorted()
    }

    @Test("Several files arrive whole and in order, and none replaces another")
    func arrive() async throws {
        defer { cleanUp() }
        let device = try await connect(client)
        let files = try [("a.txt", 0), ("b.jpg", 1), ("c.mov", 3 << 20 + 7)].map { try makeFile($0.0, size: $0.1) }
        server.send(files.map(\.url) + [files[1].url], to: device)
        await eventually { server.outgoingFiles.count == 4 && server.outgoingFiles.allSatisfy { $0.state == .sent } }
        #expect(saved == ["a.txt", "b 2.jpg", "b.jpg", "c.mov"])
        #expect(try Data(contentsOf: received.appending(path: "c.mov")) == files[2].data)
        #expect(try Data(contentsOf: received.appending(path: "b 2.jpg")) == files[1].data)
        #expect(inbox.items.map(\.file.name) == ["a.txt", "b.jpg", "c.mov", "b.jpg"])
        #expect(inbox.items.last?.state == .saved(received.appending(path: "b 2.jpg")))
        await eventually { !inbox.isReceiving }
        // The remote kept its connection, and the one for the files has ended.
        #expect(client.isConnected && server.clients == [device])

        client.clearInbox()
        server.clearFiles()
        #expect(inbox.items.isEmpty && server.outgoingFiles.isEmpty && saved.count == 4)
    }

    @Test("Folders and missing files are reported on the Mac, and the next file still works")
    func refusesFolders() async throws {
        defer { cleanUp() }
        let device = try await connect(client)
        let file = try makeFile("a.txt", size: 3)
        server.send([folder, folder.appending(path: "missing.txt"), file.url], to: device)
        await eventually { server.outgoingFiles.last?.state == .sent }
        #expect(server.outgoingFiles.map(\.state) == [
            .failed("Clickboard can’t send folders. Compress “\(folder.lastPathComponent)” first."),
            .failed("Clickboard can’t read “missing.txt”."),
            .sent,
        ])
        #expect(saved == ["a.txt"])
    }

    @Test("The phone hears why a file can't be sent any more", arguments: [true, false])
    func fileChanges(deleted: Bool) async throws {
        defer { cleanUp() }
        let device = try await connect(client)
        let first = try makeFile("first.mov", size: 8 << 20), second = try makeFile("second.txt", size: 5)
        server.send([first.url, second.url], to: device)
        // The second file waits for the first, so there is time to change it.
        if deleted { try FileManager.default.removeItem(at: second.url) } else { try Data("longer than before".utf8).write(to: second.url) }
        await eventually { server.outgoingFiles.allSatisfy(\.isDone) }
        let message = deleted ? "Clickboard can’t read “second.txt”." : "“second.txt” has changed. Send it again."
        #expect(server.outgoingFiles.map(\.state) == [.sent, .failed(message)])
        await eventually { inbox.items.last?.state == .failed(message) }
        #expect(saved == ["first.mov"])
    }

    @Test("Clearing the list on the phone stops the files, and nothing is left behind")
    func phoneStops() async throws {
        defer { cleanUp() }
        let device = try await connect(client)
        let file = try makeFile("film.mov", size: 100 << 20)
        server.send([file.url, file.url], to: device)
        await eventually { if case .receiving(let progress) = inbox.items.first?.state { progress > 0 } else { false } }
        client.clearInbox()
        #expect(!inbox.isReceiving)
        await eventually { server.outgoingFiles.allSatisfy(\.isDone) }
        for file in server.outgoingFiles {
            guard case .failed = file.state else { Issue.record("\(file.state)"); continue }
        }
        #expect(saved.isEmpty && client.isConnected)
        // The next file isn't affected.
        server.send([try makeFile("a.txt", size: 3).url], to: device)
        await eventually { server.outgoingFiles.last?.state == .sent }
        #expect(saved == ["a.txt"])
    }

    @Test("Clearing the list on the Mac stops the files, and the phone hears of it")
    func macStops() async throws {
        defer { cleanUp() }
        let device = try await connect(client)
        server.send([try makeFile("film.mov", size: 100 << 20).url], to: device)
        await eventually { if case .receiving(let progress) = inbox.items.first?.state { progress > 0 } else { false } }
        server.clearFiles()
        await eventually { inbox.items.first?.state == .failed("The Mac stopped sending “film.mov”.") }
        #expect(saved.isEmpty)
    }

    @Test("A phone can't get a file that was meant for another")
    func onlyForOneDevice() async throws {
        defer { cleanUp() }
        // This phone has no inbox, so it doesn't ask for the file by itself.
        let other = RemoteClient(name: "Other", identity: { [other = DeviceIdentity()] in other }, trustedMacs: TrustedDevices(defaults: nil), defaults: nil)
        let owner = RemoteClient(name: "Owner", identity: { [owner = DeviceIdentity()] in owner }, trustedMacs: TrustedDevices(defaults: nil), defaults: nil)
        let device = try await connect(owner)
        _ = try await connect(other)
        server.send([try makeFile("secret.txt", size: 3).url], to: device)
        let offer = try #require(server.outgoingFiles.first?.offer)
        let task = try await other.openTask()
        await #expect(throws: MacTaskError("The Mac no longer sends this file.")) { try await task.receive(offer, into: folder) }
        await task.close()
        #expect(server.outgoingFiles.first?.state == .waiting)

        let owned = try await owner.openTask()
        #expect(try Data(contentsOf: try await owned.receive(offer, into: folder)).count == 3)
        await owned.close()
        await eventually { server.outgoingFiles.first?.state == .sent }
    }

    @Test("A file that the phone didn't ask for is offered again when it reconnects")
    func offeredAgain() async throws {
        defer { cleanUp() }
        let device = try await connect(client)
        client.disconnect()
        await eventually { server.clients.isEmpty }
        // The phone left just before the user sent this.
        server.send([try makeFile("a.txt", size: 3).url], to: device)
        #expect(server.outgoingFiles.first?.state == .waiting)
        _ = try await connect(client)
        await eventually { server.outgoingFiles.first?.state == .sent }
        #expect(saved == ["a.txt"] && inbox.items.count == 1)
    }
}
