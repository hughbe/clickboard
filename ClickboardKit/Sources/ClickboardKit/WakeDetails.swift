import Communicate
import Foundation
import Network

/// What a phone needs to wake a Mac that sleeps. The Mac sends it while it is awake.
public struct WakeDetails: Codable, Sendable, Hashable {
    /// One of the Mac's connections to the network.
    public struct Interface: Codable, Sendable, Hashable {
        /// The hardware address, such as `a4:83:e7:01:02:03`.
        public var hardwareAddress: String
        /// The IPv4 address.
        public var host: String

        public init(hardwareAddress: String, host: String) {
            self.hardwareAddress = hardwareAddress
            self.host = host
        }
    }

    public var interfaces: [Interface]
    /// The port that Clickboard listens on. It stays the same while the Mac sleeps.
    public var port: UInt16
    /// Whether the Mac is set to wake for network access, or `nil` if that isn't known.
    public var isAllowed: Bool?

    public init(interfaces: [Interface], port: UInt16, isAllowed: Bool? = nil) {
        self.interfaces = interfaces
        self.port = port
        self.isAllowed = isAllowed
    }

    // MARK: Saving

    private static let key = "wakeDetails"

    private struct Entry: Codable {
        var mac: PublicIdentity
        var details: WakeDetails
    }

    private static func entries(in defaults: UserDefaults) -> [Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    /// Reads what was saved about a Mac.
    static func saved(for mac: PublicIdentity, in defaults: UserDefaults) -> WakeDetails? {
        entries(in: defaults).first { $0.mac == mac }?.details
    }

    /// Replaces what is saved about a Mac. Pass `nil` to remove it.
    static func save(_ details: WakeDetails?, for mac: PublicIdentity, in defaults: UserDefaults) {
        var entries = entries(in: defaults).filter { $0.mac != mac }
        if let details { entries.append(Entry(mac: mac, details: details)) }
        defaults.set(try? JSONEncoder().encode(entries), forKey: key)
    }

    // MARK: Waking

    /// The message that wakes a network interface: six bytes of 255, then its hardware address 16 times.
    /// Returns `nil` if the address isn't valid.
    static func magicPacket(for hardwareAddress: String) -> Data? {
        let parts = hardwareAddress.split(separator: ":", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard parts.count == 6, bytes.count == 6 else { return nil }
        return Data(repeating: 0xFF, count: 6) + Data(Array(repeating: bytes, count: 16).joined())
    }

    /// Sends the message to each of the Mac's addresses. There is no answer.
    ///
    /// It goes to the Mac's own address and not to the whole network, because iOS allows that only for
    /// apps that Apple has approved.
    func sendMagicPackets(port: UInt16 = 9) async {
        await withTaskGroup(of: Void.self) { group in
            for interface in interfaces {
                guard let packet = Self.magicPacket(for: interface.hardwareAddress) else { continue }
                group.addTask {
                    let connection = NWConnection(
                        host: NWEndpoint.Host(interface.host), port: NWEndpoint.Port(rawValue: port)!, using: .udp
                    )
                    connection.start(queue: .global())
                    let (sent, continuation) = AsyncStream.makeStream(of: Void.self)
                    connection.send(content: packet, completion: .contentProcessed { _ in continuation.finish() })
                    // Without a network, the message is never sent.
                    let limit = Task {
                        try? await Task.sleep(for: .seconds(1))
                        continuation.finish()
                    }
                    for await _ in sent {}
                    limit.cancel()
                    connection.cancel()
                }
            }
        }
    }
}
