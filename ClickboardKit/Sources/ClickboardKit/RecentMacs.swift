import Communicate

extension TrustedDevices {
    /// Every trusted device, starting with the one that connected last.
    public var mostRecentFirst: [TrustedDevice] {
        all.sorted { ($0.lastConnectedAt ?? $0.pairedAt) > ($1.lastConnectedAt ?? $1.pairedAt) }
    }
}
