import Foundation

/// What the Watch asks the iPhone to do on the Mac.
nonisolated enum WatchCommand: Codable, Sendable, Hashable {
    case nextSlide, previousSlide, playPause
    /// Runs one of the user's buttons.
    case button(id: UUID)
}

/// What became of a ``WatchCommand``, and how long it took.
nonisolated struct WatchReply: Codable, Sendable, Hashable {
    /// Why it didn't work, written for the user, or `nil` if it did.
    var failure: String?
    /// How long the iPhone took to connect to the Mac, in seconds, or `nil` if it still was connected.
    var connecting: Double?
    /// Whether the iPhone was locked.
    var wasLocked: Bool
}

/// What the Watch shows. The iPhone sends this whenever it changes.
nonisolated struct WatchContent: Codable, Sendable, Hashable {
    struct Button: Codable, Sendable, Hashable, Identifiable {
        var id: UUID
        var title: String
        /// The name of an SF Symbol.
        var symbol: String
        /// The name of one of the colors that a button can have.
        var color: String
    }

    /// The Mac that the commands go to, or `nil` if the iPhone hasn't paired with one.
    var macName: String?
    var buttons: [Button] = []

    /// The key of the encoded content in the application context.
    static let contextKey = "content"
}
