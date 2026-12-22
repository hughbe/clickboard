import CryptoKit
import Foundation
import Observation

/// A phone that has paired with this Mac.
public struct PairedDevice: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// The name the phone gave when it paired.
    public var name: String
    /// The SHA-256 hash of the phone's token, in hexadecimal. The token itself is not kept.
    public var tokenHash: String
    public var pairedAt: Date
    public var lastConnectedAt: Date?
}

/// The phones that may control this Mac without pairing again.
@Observable
@MainActor
public final class PairingStore {
    public private(set) var devices: [PairedDevice]

    private let defaults: UserDefaults
    private let key: String

    /// Creates a store that keeps its devices in `defaults` under `key`.
    public init(defaults: UserDefaults = .standard, key: String = "pairedDevices") {
        self.defaults = defaults
        self.key = key
        devices = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([PairedDevice].self, from: $0) } ?? []
    }

    /// Remembers a newly paired phone, and makes the token to give it.
    public func add(name: String) -> (device: PairedDevice, token: String) {
        let token = Self.makeToken()
        let device = PairedDevice(id: UUID(), name: name, tokenHash: Self.hash(token), pairedAt: .now)
        devices.append(device)
        save()
        return (device, token)
    }

    /// The device that was given `token`, after noting that it connected now.
    public func authenticate(token: String) -> PairedDevice? {
        let hash = Self.hash(token)
        guard let index = devices.firstIndex(where: { $0.tokenHash == hash }) else { return nil }
        devices[index].lastConnectedAt = .now
        save()
        return devices[index]
    }

    /// Forgets a device. It must pair again to connect.
    public func remove(_ device: PairedDevice) {
        devices.removeAll { $0.id == device.id }
        save()
    }

    /// A random six-digit code for the user to type on the phone.
    public static func makeCode() -> String {
        String(format: "%06d", Int.random(in: 0..<1_000_000))
    }

    private static func makeToken() -> String {
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        return Data(bytes).base64EncodedString()
    }

    private static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(devices), forKey: key)
    }
}
