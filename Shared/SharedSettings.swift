import ClickboardKit
import Foundation

extension UserDefaults {
    /// Settings that the app shares with its extensions, which run in processes of their own.
    nonisolated(unsafe) static let shared: UserDefaults = {
        guard let shared = UserDefaults(suiteName: "group.com.hughbe.Clickboard") else { return .standard }
        // Earlier versions of the app saved these where the extensions can't read them.
        for key in [CustomButtons.settingsKey, "trustedDevices", "lastMacAddress"] {
            guard let value = UserDefaults.standard.object(forKey: key) else { continue }
            if shared.object(forKey: key) == nil { shared.set(value, forKey: key) }
            UserDefaults.standard.removeObject(forKey: key)
        }
        return shared
    }()
}

/// The buttons that failed when they were last run from outside the app.
///
/// iOS doesn't show an error from a control, so the control reads this and shows it.
nonisolated enum FailedButtons {
    private static let key = "failedButtons"

    static func contains(_ id: UUID) -> Bool {
        UserDefaults.shared.stringArray(forKey: key)?.contains(id.uuidString) ?? false
    }

    /// Notes whether a button's last run failed.
    ///
    /// - Returns: Whether this is a change.
    static func set(_ failed: Bool, for id: UUID) -> Bool {
        guard contains(id) != failed else { return false }
        var ids = UserDefaults.shared.stringArray(forKey: key) ?? []
        if failed { ids.append(id.uuidString) } else { ids.removeAll { $0 == id.uuidString } }
        UserDefaults.shared.set(ids, forKey: key)
        return true
    }

    /// Forgets every failure.
    ///
    /// - Returns: Whether there were any.
    static func removeAll() -> Bool {
        guard UserDefaults.shared.object(forKey: key) != nil else { return false }
        UserDefaults.shared.removeObject(forKey: key)
        return true
    }
}

extension CustomButtons {
    /// The name of the setting that keeps the user's buttons in ``UserDefaults/shared``.
    nonisolated static let settingsKey = "customButtons"

    /// The user's buttons as they are now.
    nonisolated static var saved: CustomButtons {
        UserDefaults.shared.string(forKey: settingsKey).flatMap(CustomButtons.init(rawValue:)) ?? CustomButtons()
    }
}
