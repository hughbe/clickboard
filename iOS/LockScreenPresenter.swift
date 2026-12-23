import ActivityKit
import ClickboardKit
import SwiftUI

/// Keeps the slide buttons and the timer on the Lock Screen while the Present page is open.
final class LockScreenPresenter {
    static let shared = LockScreenPresenter()

    private var isPresenting = false
    private var failure: String?
    /// Whether the Lock Screen shows that the talk is over its limit.
    private var showsOver = false

    /// Lets the buttons on the Lock Screen work. Call this as soon as the app starts, because iOS can start it
    /// in the background for a tap.
    func start() {
        PresentationActions.changeSlide = { isNext in
            let result = await BackgroundRemote.shared.run(isNext ? .nextSlide : .previousSlide)
            // There is only room for a short text.
            let failure = result.unreachableMac.map { "Can’t reach \($0)." } ?? result.failure
            guard self.failure != failure || self.isOver != self.showsOver else { return }
            self.failure = failure
            await self.update()
        }
        PresentationActions.toggleTimer = {
            var timer = self.timer
            if timer.isRunning { timer.pause(at: .now) } else { timer.start(at: .now) }
            UserDefaults.standard.set(timer.rawValue, forKey: SettingsKey.presentationTimer)
            await self.update()
        }
    }

    /// Call this when the Present page opens.
    func begin(on macName: String) {
        isPresenting = true
        failure = nil
        // It can't be read once the iPhone is locked.
        BackgroundRemote.shared.identity = try? Phone.identity()
        let content = content
        showsOver = content.state.isOver
        Task {
            await endActivities()
            // The user can turn Live Activities off in Settings, and may have closed the page meanwhile.
            guard isPresenting, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            _ = try? Activity.request(attributes: PresentationAttributes(macName: macName), content: content)
        }
    }

    /// Call this when the Present page closes.
    func end() {
        isPresenting = false
        // The page also closes if the app loses the Mac while the iPhone is locked. The buttons can connect
        // again by themselves, so they stay until the user opens the app.
        if UIApplication.shared.applicationState != .background { endIfClosed() }
    }

    /// Removes the buttons unless the Present page is open. Call this when the user opens the app.
    func endIfClosed() {
        guard !isPresenting else { return }
        BackgroundRemote.shared.identity = nil
        Task { await endActivities() }
    }

    func update() async {
        let content = content
        showsOver = content.state.isOver
        for activity in Activity<PresentationAttributes>.activities { await activity.update(content) }
    }

    private func endActivities() async {
        for activity in Activity<PresentationAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private var timer: PresentationTimer {
        UserDefaults.standard.string(forKey: SettingsKey.presentationTimer).flatMap(PresentationTimer.init) ?? PresentationTimer()
    }

    private var isOver: Bool { timer.phase(at: .now) == .over }

    private var content: ActivityContent<PresentationAttributes.ContentState> {
        let timer = timer
        return ActivityContent(
            state: .init(savedTimer: timer.rawValue, isOver: isOver, failure: failure),
            // The time turns red then, without the app having to run.
            staleDate: timer.limit == nil ? nil : timer.clockDate
        )
    }
}

extension CustomButton {
    static let nextSlide = CustomButton(title: "Next", steps: [.shortcut(key: .rightArrow, modifiers: [])])
    static let previousSlide = CustomButton(title: "Previous", steps: [.shortcut(key: .leftArrow, modifiers: [])])
}
