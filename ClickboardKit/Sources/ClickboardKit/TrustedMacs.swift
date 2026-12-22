import Communicate
import Foundation

/// The Macs that this phone has paired with, by the public keys they proved to have.
///
/// Public keys aren't secret, so they are kept in the app's settings and not in the keychain.
@MainActor
public final class TrustedMacs {
    private let defaults: UserDefaults
    private let key: String

    /// Creates a list that is kept in `defaults` under `key`.
    public init(defaults: UserDefaults = .standard, key: String = "trustedMacs") {
        self.defaults = defaults
        self.key = key
    }

    public func contains(_ identity: PublicIdentity) -> Bool {
        saved.contains(identity.rawRepresentation)
    }

    public func add(_ identity: PublicIdentity) {
        guard !contains(identity) else { return }
        defaults.set(saved + [identity.rawRepresentation], forKey: key)
    }

    public func remove(_ identity: PublicIdentity) {
        defaults.set(saved.filter { $0 != identity.rawRepresentation }, forKey: key)
    }

    private var saved: [Data] {
        defaults.array(forKey: key) as? [Data] ?? []
    }
}
