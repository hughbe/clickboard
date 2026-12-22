import Foundation

/// The contents of a file that keeps the user's buttons, for another iPhone or after a reset.
public struct ButtonBackup: Sendable, Hashable {
    public var buttons: [CustomButton]

    /// Backs up the user's buttons.
    public init(_ buttons: CustomButtons) {
        self.buttons = buttons.all
    }

    private struct File: Codable {
        var clickboardButtons: [CustomButton]
    }

    /// Reads a file.
    ///
    /// - Throws: ``MacTaskError`` with a message for the user if it isn't a backup.
    public init(contentsOf data: Data) throws {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            throw MacTaskError("This file isn’t a backup of Clickboard’s buttons.")
        }
        buttons = file.clickboardButtons.filter(\.isComplete).map { button in
            var button = button
            // A later version of the app may have symbols that this one can't show.
            if !CustomButton.symbols.contains(button.symbol) { button.symbol = "star" }
            return button
        }
        guard !buttons.isEmpty else { throw MacTaskError("There are no buttons in this file.") }
    }

    /// What to write to a file.
    public var data: Data {
        get throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(File(clickboardButtons: buttons))
        }
    }
}
