import ClickboardKit
import Communicate
import UIKit
import WatchConnectivity

/// Carries out what the user taps on their Watch.
///
/// iOS starts the app in the background for a message from the Watch, even while the iPhone is locked. The
/// connection to the Mac stays open for a while after each tap, so that the next one is faster.
final class WatchRemote: NSObject {
    static let shared = WatchRemote()

    /// How long to keep the connection after a tap. iOS suspends the app about 30 seconds after it goes to
    /// the background.
    private static let idleTime = Duration.seconds(20)

    private var connection: (task: MacTask, mac: TrustedDevice.ID)?
    /// The latest command. Each waits for the one before, so that they arrive in order.
    private var latest: Task<WatchReply, Never>?
    private var closing: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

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
        stayAwake()
        let previous = latest
        let current = Task {
            _ = await previous?.value
            return await perform(command)
        }
        latest = current
        let reply = await current.value
        if latest == current { closeLater() }
        return reply
    }

    private func perform(_ command: WatchCommand) async -> WatchReply {
        var reply = WatchReply(wasLocked: !UIApplication.shared.isProtectedDataAvailable)
        guard let button = button(for: command) else {
            reply.failure = "That button was deleted."
            return reply
        }
        guard let mac = Phone.recentMacs.first else {
            reply.failure = "Connect to your Mac on your iPhone first."
            return reply
        }
        do {
            let task: MacTask
            if let connection, connection.mac == mac.id, connection.task.isOpen {
                task = connection.task
            } else {
                await close()
                let start = ContinuousClock.now
                task = try await Phone.connect(to: mac)
                reply.connecting = (ContinuousClock.now - start) / .seconds(1)
                connection = (task, mac.id)
            }
            try await task.run(button, timeout: .seconds(10))
        } catch {
            reply.failure = error.localizedDescription
            await close()
        }
        return reply
    }

    /// What to do for a command, or `nil` if it is a button that the user has deleted.
    private func button(for command: WatchCommand) -> CustomButton? {
        switch command {
        case .nextSlide: CustomButton(title: "Next", steps: [.shortcut(key: .rightArrow, modifiers: [])])
        case .previousSlide: CustomButton(title: "Back", steps: [.shortcut(key: .leftArrow, modifiers: [])])
        case .playPause: CustomButton(title: "Play or Pause", steps: [.media(key: .playPause)])
        case .button(let id): CustomButtons.saved.all.first { $0.id == id }
        }
    }

    // MARK: Connection

    private func stayAwake() {
        closing?.cancel()
        closing = nil
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Watch") {
            // iOS is about to suspend the app, which would leave the Mac with a dead connection.
            MainActor.assumeIsolated {
                self.closing?.cancel()
                let connection = self.connection
                self.connection = nil
                Task { await connection?.task.close() }
                self.letSleep()
            }
        }
    }

    private func closeLater() {
        closing = Task {
            guard (try? await Task.sleep(for: Self.idleTime)) != nil else { return }
            await close()
            // Another tap may have come meanwhile.
            if !Task.isCancelled { letSleep() }
        }
    }

    private func close() async {
        guard let connection else { return }
        self.connection = nil
        await connection.task.close()
    }

    private func letSleep() {
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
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
