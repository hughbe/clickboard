import ClickboardKit
import UIKit
import WatchConnectivity

/// Carries out what the user taps on their Watch.
///
/// iOS starts the app in the background for a message from the Watch, even while the iPhone is locked.
final class WatchRemote: NSObject {
    static let shared = WatchRemote()

    /// Starts listening to the Watch. Call this as soon as the app starts.
    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Sends the user's buttons and the Mac's name to the Watch.
    func update() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isWatchAppInstalled else { return }
        // The Watch is of little use if the iPhone has to be unlocked first.
        Phone.allowKeyWhileLocked()
        let content = WatchContent(
            macName: Phone.recentMacs.first?.name,
            buttons: CustomButtons.saved.all.map { .init(id: $0.id, title: $0.title, symbol: $0.symbol, color: $0.color.rawValue) }
        )
        guard let data = try? JSONEncoder().encode(content) else { return }
        try? WCSession.default.updateApplicationContext([WatchContent.contextKey: data])
    }

    // MARK: Commands

    private func carryOut(_ command: WatchCommand) async -> WatchReply {
        var reply = WatchReply(wasLocked: !UIApplication.shared.isProtectedDataAvailable)
        guard let button = button(for: command) else {
            reply.failure = "That button was deleted."
            return reply
        }
        let result = await BackgroundRemote.shared.run(button)
        reply.failure = result.failure
        reply.connecting = result.connecting
        return reply
    }

    /// What to do for a command, or `nil` if it is a button that the user has deleted.
    private func button(for command: WatchCommand) -> CustomButton? {
        switch command {
        case .nextSlide: .nextSlide
        case .previousSlide: .previousSlide
        case .playPause: CustomButton(title: "Play or Pause", steps: [.media(key: .playPause)])
        case .button(let id): CustomButtons.saved.all.first { $0.id == id }
        }
    }
}

extension WatchRemote: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in update() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in update() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // The user switched to another Watch.
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        // WatchConnectivity lets any thread call this.
        nonisolated(unsafe) let answer = replyHandler
        Task { @MainActor in
            let reply = if let command = try? JSONDecoder().decode(WatchCommand.self, from: data) {
                await carryOut(command)
            } else {
                WatchReply(failure: "Update Clickboard on your iPhone and your Watch.", wasLocked: false)
            }
            answer((try? JSONEncoder().encode(reply)) ?? Data())
        }
    }
}
