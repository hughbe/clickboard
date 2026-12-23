import ClickboardKit
import Foundation

/// Carries out the steps of a button in order.
///
/// The steps after one that opens an app are meant for that app, so the runner waits until it is in
/// front, and stops if the user switches to another app before the next key press.
@MainActor
struct StepRunner {
    let host: any HostController
    /// How long to wait for an app to come to the front.
    var openingTimeout = Duration.seconds(15)
    /// How long an app gets between coming to the front and the next step, to show its window.
    var settlingTime = Duration.milliseconds(400)
    /// The time between two steps, so that an app can react to the first.
    var gap = Duration.milliseconds(100)
    /// How long to wait for an app that has just opened to show a window.
    var windowTimeout = Duration.seconds(5)

    /// Carries out the steps, and returns after the last one.
    ///
    /// - Parameters:
    ///   - steps: What to do.
    ///   - app: The app that must be in front, or `nil` if it doesn't matter.
    /// - Throws: An error whose description is shown to the user on the phone, or `CancellationError`.
    func run(_ steps: [CustomButton.Step], onlyIn app: InstalledApp? = nil) async throws {
        if let app, host.status().frontApp?.bundleID != app.bundleID {
            throw HostError("\(app.name) isn’t in front on the Mac, so the button did nothing.")
        }
        /// The app that the next key press is meant for, if it is known.
        var target = app
        for (index, step) in steps.enumerated() {
            if index > 0 { try await Task.sleep(for: gap) }
            try Task.checkCancellation()

            switch step {
            case .openApp(let bundleID, let name):
                try await host.perform(.openApp(bundleID: bundleID))
                // Nothing depends on when the last app opens, and an app without a Dock icon never comes
                // to the front.
                guard index < steps.count - 1 else { break }
                let app = InstalledApp(bundleID: bundleID, name: name)
                try await waitUntilInFront(app)
                target = app
            case .shortcut, .type:
                try checkKeyboard(for: target)
                if let command = step.command { try await host.perform(command) }
                // A shortcut can switch to another app on purpose.
                if case .shortcut = step { target = nil }
            case .media(let key):
                // The Mac mutes itself without pressing a key. No media key goes to the app in front.
                if key != .mute { try checkKeyboard(for: nil) }
                try await host.perform(.media(key))
            case .window(let action):
                try checkKeyboard(for: target)
                try await move(action, for: target)
            case .wait(let seconds):
                let range = CustomButton.Step.waitingTimes
                try await Task.sleep(for: .seconds(min(max(seconds, range.lowerBound), range.upperBound)))
            }
        }
    }

    private func waitUntilInFront(_ app: InstalledApp) async throws {
        let deadline = ContinuousClock.now + openingTimeout
        while host.status().frontApp?.bundleID != app.bundleID {
            guard ContinuousClock.now < deadline else {
                throw HostError("\(app.name) didn’t come to the front in time, so the Mac skipped the steps after it.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: settlingTime)
    }

    /// Moves the front window. If the app was opened by an earlier step, waits until it has one.
    private func move(_ action: WindowAction, for target: InstalledApp?) async throws {
        let deadline = ContinuousClock.now + windowTimeout
        while true {
            do {
                return try await host.perform(.window(action: action))
            } catch let error as NoWindowError {
                guard target != nil, ContinuousClock.now < deadline else { throw error }
            }
            try await Task.sleep(for: .milliseconds(100))
            try checkKeyboard(for: target)
        }
    }

    private func checkKeyboard(for target: InstalledApp?) throws {
        let status = host.status()
        guard status.canControlInput else {
            throw HostError("Clickboard needs permission to control the Mac before it can press keys or move windows. Click its icon in the Mac’s menu bar to set it up.")
        }
        if let target, status.frontApp?.bundleID != target.bundleID {
            throw HostError("\(target.name) was no longer in front, so the Mac skipped the remaining steps.")
        }
    }
}
