import ClickboardKit
import Communicate
import UIKit

/// What this iPhone uses to connect to Macs. The remote, quick access and the share sheet share it.
enum Phone {
    /// The app's list of the Macs that this iPhone has paired with.
    ///
    /// Only the app may use this. It is read once, and an extension's process can outlive a change that
    /// the app makes to the list.
    static let trustedMacs = TrustedDevices(defaults: .shared)

    /// The Macs that this iPhone has paired with, as saved now, starting with the one that the remote
    /// last connected to.
    static var recentMacs: [TrustedDevice] {
        TrustedDevices(defaults: .shared).mostRecentFirst
    }

    /// The name that Macs show for this iPhone.
    static var name: String { UIDevice.current.name }

    /// The key that Macs recognize this iPhone by.
    ///
    /// The app keeps it in the keychain group with the app's own name. The share sheet's entitlements
    /// let it read that group too.
    static func identity() throws -> DeviceIdentity { try .stored(in: "Clickboard") }

    /// Lets the key be read while this iPhone is locked, so that the user's Watch works then too.
    static func allowKeyWhileLocked() {
        // If this fails, the Watch still works while the iPhone is unlocked.
        _ = try? DeviceIdentity.stored(in: "Clickboard", whileLocked: true)
    }

    /// Finds a Mac and connects to it for one task.
    ///
    /// - Parameter identity: The key that Macs recognize this iPhone by, or `nil` to read it.
    /// - Throws: `MacTaskError` with a message for the user, or `CancellationError`.
    static func connect(to mac: TrustedDevice, identity: DeviceIdentity? = nil) async throws -> MacTask {
        // Connecting updates the list that it is given. An extension must not save its copy of the list,
        // because the app may have changed the list since.
        let macs = TrustedDevices(defaults: nil)
        macs.add(mac)
        let communicator = Communicator(
            serviceType: Clickboard.serviceType, name: name, identity: try identity ?? Self.identity(),
            maximumMessageSize: Clickboard.maximumMessageSize
        )
        return try await MacTask.find(mac, using: communicator, trustedMacs: macs, address: SavedAddress(from: .shared))
    }

    /// Runs a button on the Mac that this iPhone last connected to, over a connection of its own.
    ///
    /// iOS gives an intent 30 seconds, so everything here has to fit in that.
    static func run(_ button: CustomButton) async throws {
        guard let mac = recentMacs.first else { throw MacTaskError("Open Clickboard and connect to your Mac first.") }
        let task = try await connect(to: mac)
        do {
            try await task.run(button, timeout: .seconds(15))
        } catch {
            await task.close()
            throw error
        }
        await task.close()
    }
}
