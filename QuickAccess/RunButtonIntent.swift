import AppIntents
import ClickboardKit
import Communicate
import UIKit
import WidgetKit

/// Runs one of the user's buttons without opening the app.
///
/// A live activity intent always runs in the app and not in the extension with the controls. Only the
/// app has the key that the Mac recognizes this iPhone by.
struct RunButtonIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Run a Button"
    static let description = IntentDescription("Runs one of your buttons on the Mac that this iPhone last connected to.")
    static let supportedModes: IntentModes = .background
    /// Someone who picks up a locked iPhone must not be able to control the Mac. The key can't be read
    /// while the iPhone is locked, either.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Button", requestValueDialog: "Which button?")
    var button: ButtonEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$button)")
    }

    init() {}

    init(_ button: ButtonEntity) {
        self.button = button
    }

    func perform() async throws -> some IntentResult {
        do {
            guard let button = CustomButtons.saved.all.first(where: { $0.id == self.button.id }) else {
                throw MacTaskError("The button “\(self.button.title)” was deleted.")
            }
            try await Phone.run(button)
            if FailedButtons.set(false, for: button.id) { ControlCenter.shared.reloadAllControls() }
            return .result()
        } catch {
            _ = FailedButtons.set(true, for: button.id)
            ControlCenter.shared.reloadAllControls()
            throw QuickAccessError(message: error.localizedDescription)
        }
    }
}

/// An error whose message Siri and Shortcuts show.
nonisolated struct QuickAccessError: Error, CustomLocalizedStringResourceConvertible {
    var message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// What this iPhone uses to connect to Macs, shared by the remote and by quick access.
enum Phone {
    static let trustedMacs = TrustedDevices()

    /// The name that Macs show for this iPhone.
    static var name: String { UIDevice.current.name }

    static func identity() throws -> DeviceIdentity { try .stored(in: "Clickboard") }

    /// Runs a button on the Mac that this iPhone last connected to, over a connection of its own.
    ///
    /// iOS gives an intent 30 seconds, so everything here has to fit in that.
    static func run(_ button: CustomButton) async throws {
        guard let mac = trustedMacs.all.max(by: { ($0.lastConnectedAt ?? $0.pairedAt) < ($1.lastConnectedAt ?? $1.pairedAt) }) else {
            throw MacTaskError("Open Clickboard and connect to your Mac first.")
        }
        let communicator = Communicator(
            serviceType: Clickboard.serviceType, name: name, identity: try identity(),
            maximumMessageSize: Clickboard.maximumMessageSize
        )
        let task = try await MacTask.find(mac, using: communicator, trustedMacs: trustedMacs, address: SavedAddress(from: .standard))
        do {
            try await task.run(button, timeout: .seconds(15))
        } catch {
            await task.close()
            throw error
        }
        await task.close()
    }
}
