import AppIntents
import WidgetKit

/// Offers the user's buttons to Siri, Spotlight, the Shortcuts app and the Action button.
struct ClickboardShortcuts: AppShortcutsProvider {
    static let shortcutTileColor = ShortcutTileColor.orange

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunButtonIntent(),
            phrases: [
                "Run \(\.$button) in \(.applicationName)",
                "Press \(\.$button) in \(.applicationName)",
                "Run a button in \(.applicationName)",
            ],
            shortTitle: "Run a Button",
            systemImageName: "command.square"
        )
    }

    /// Tells the system and the Watch that the user's buttons have changed.
    @MainActor static func buttonsDidChange() {
        updateAppShortcutParameters()
        ControlCenter.shared.reloadAllControls()
        WatchRemote.shared.update()
    }
}
