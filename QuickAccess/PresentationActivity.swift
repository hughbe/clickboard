import ActivityKit
import AppIntents
import ClickboardKit

/// The slide buttons and the timer on the Lock Screen, while the user presents.
nonisolated struct PresentationAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// A `PresentationTimer` as text.
        var savedTimer: String
        /// Whether the talk was over its limit when the app last updated the Lock Screen.
        var isOver: Bool
        /// Why the last tap didn't work, written for the user.
        var failure: String?

        var timer: PresentationTimer { PresentationTimer(rawValue: savedTimer) ?? PresentationTimer() }
    }

    var macName: String
}

/// What the buttons on the Lock Screen do. The app sets these, and their intents always run in the app.
enum PresentationActions {
    static var changeSlide: (@MainActor (_ isNext: Bool) async -> Void)?
    static var toggleTimer: (@MainActor () async -> Void)?
}

/// Changes the slide on the Mac. Works while the iPhone is locked, because the user chose to present.
struct ChangeSlideIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Change Slide"
    static let isDiscoverable = false

    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    @Parameter(title: "Next")
    var isNext: Bool

    init() {}

    init(isNext: Bool) {
        self.isNext = isNext
    }

    func perform() async throws -> some IntentResult {
        await PresentationActions.changeSlide?(isNext)
        return .result()
    }
}

/// Starts or pauses the timer of the talk.
struct TogglePresentationTimerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start or Pause the Timer"
    static let isDiscoverable = false

    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    func perform() async throws -> some IntentResult {
        await PresentationActions.toggleTimer?()
        return .result()
    }
}
