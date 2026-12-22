import AppIntents
import ClickboardKit
import WidgetKit

/// Runs one of the user's buttons without opening the app.
///
/// A live activity intent always runs in the app and not in the extension with the controls. That
/// extension can't read the key that the Mac recognizes this iPhone by.
struct RunButtonIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Run a Button"
    static let description = IntentDescription("Runs one of your buttons on the Mac that this iPhone last connected to.")
    static let supportedModes: IntentModes = .background
    /// Someone who picks up a locked iPhone must not be able to control the Mac. The key can't be read
    /// while the iPhone is locked, either.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    // Xcode 26 doesn't have this type.
    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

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
