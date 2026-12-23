@testable import ClickboardServer
import ClickboardKit
import Communicate
import Foundation
import Testing

@MainActor
@Suite("What devices tell each other about themselves", .timeLimit(.minutes(1)))
struct DeviceDetailsTests {
    @Test("Both devices show the other's details, and their changes")
    func exchange() async throws {
        let host = RecordingHost(), key = DeviceIdentity()
        let server = RemoteServer(name: "Test Mac", identity: DeviceIdentity(), host: host, trustedDevices: TrustedDevices(defaults: nil), advertise: false)
        let client = RemoteClient(name: "Phone", identity: { key }, trustedMacs: TrustedDevices(defaults: nil), defaults: nil)
        let phone = DeviceDetails(model: "iPhone 17", system: "iOS 26.0", battery: .init(percent: 80, isPluggedIn: true))
        client.phoneDetails = phone
        server.start()
        defer { server.stop() }
        await eventually { server.listeningPort != nil }
        client.connect(host: "127.0.0.1", port: try #require(server.listeningPort))
        await eventually { client.pairing.request != nil }
        // Nothing is shared before the devices trust each other.
        #expect(client.macDetails == nil && server.clients.isEmpty)
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.macDetails == host.details && server.clients.first?.details == phone }

        host.details.battery?.percent = 59
        client.phoneDetails?.battery?.percent = 81
        await eventually { client.macDetails?.battery?.percent == 59 && server.clients.first?.details?.battery?.percent == 81 }

        client.disconnect()
        #expect(client.macDetails == nil)
        await eventually { server.clients.isEmpty }
    }

    @Test("Values are kept in range, and small changes in free space are ignored")
    func rounding() {
        #expect(DeviceDetails.Battery(percent: 130, isPluggedIn: false).percent == 100)
        typealias Storage = DeviceDetails.Storage
        #expect(Storage(available: 19_129_053_184, total: 245_107_195_904) == Storage(available: 19_100_000_001, total: 245_107_195_904))
        #expect(Storage(available: -1, total: 1).available == 0)
    }

    @Test("The names of models are known, and unknown ones don't get a wrong name")
    func models() {
        #expect(DeviceDetails.modelName(for: "iPhone17,1") == "iPhone 16 Pro")
        #expect(DeviceDetails.modelName(for: "iPhone99,9") == nil)
    }

    @Test("This Mac can say what it is")
    func thisMac() async throws {
        let details = MacDetails.current()
        #expect(!details.model.isEmpty && details.system.hasPrefix("macOS "))
        let storage = try #require(await MacDetails.storage())
        #expect(storage.total > 0 && storage.available <= storage.total)
    }
}
