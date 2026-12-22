import Communicate
import Foundation
import Observation

/// A phone that has paired with this Mac.
public struct PairedDevice: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// The name the phone gave when it paired.
    public var name: String
    /// The public key that the phone proves to have each time it connects.
    public var identity: PublicIdentity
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

    /// Remembers a newly paired phone. If the phone was paired before, the new pairing replaces
    /// the old one.
    @discardableResult
    public func add(name: String, identity: PublicIdentity) -> PairedDevice {
        let device = PairedDevice(id: UUID(), name: name, identity: identity, pairedAt: .now)
        devices.removeAll { $0.identity == identity }
        devices.append(device)
        save()
        return device
    }

    /// The paired phone with this identity, after noting its name and that it connected now.
    public func recognize(_ identity: PublicIdentity, name: String) -> PairedDevice? {
        guard let index = devices.firstIndex(where: { $0.identity == identity }) else { return nil }
        devices[index].name = name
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

    private func save() {
        defaults.set(try? JSONEncoder().encode(devices), forKey: key)
    }
}
