import ClickboardKit
import Communicate
import UIKit

/// Runs buttons for the Watch and the Lock Screen, while the app may be in the background.
///
/// The connection to the Mac stays open for a while after each button, so that the next one is faster.
final class BackgroundRemote {
    static let shared = BackgroundRemote()

    /// How long to keep the connection after a tap. iOS suspends the app about 30 seconds after it goes to
    /// the background.
    private static let idleTime = Duration.seconds(20)

    /// The key that the Mac recognizes this iPhone by, if it was read before. The keychain can't be read
    /// while the iPhone is locked.
    var identity: DeviceIdentity?

    struct Result {
        /// Why it didn't work, written for the user.
        var failure: String?
        /// The name of the Mac, if the iPhone couldn't connect to it.
        var unreachableMac: String?
        /// How long it took to connect, in seconds, or `nil` if it still was connected.
        var connecting: Double?
    }

    private var connection: (task: MacTask, mac: TrustedDevice.ID)?
    /// The latest button. Each waits for the one before, so that they arrive in order.
    private var latest: Task<Result, Never>?
    private var closing: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    /// Runs a button on the Mac that this iPhone last connected to.
    func run(_ button: CustomButton) async -> Result {
        stayAwake()
        let previous = latest
        let current = Task {
            _ = await previous?.value
            return await perform(button)
        }
        latest = current
        let result = await current.value
        if latest == current { closeLater() }
        return result
    }

    private func perform(_ button: CustomButton) async -> Result {
        var result = Result()
        guard let mac = Phone.recentMacs.first else {
            result.failure = "Connect to your Mac on your iPhone first."
            return result
        }
        do {
            let task: MacTask
            if let connection, connection.mac == mac.id, connection.task.isOpen {
                task = connection.task
            } else {
                await close()
                let start = ContinuousClock.now
                do {
                    task = try await Phone.connect(to: mac, identity: identity)
                } catch {
                    result.unreachableMac = mac.name
                    throw error
                }
                result.connecting = (ContinuousClock.now - start) / .seconds(1)
                connection = (task, mac.id)
            }
            try await task.run(button, timeout: .seconds(10))
        } catch {
            result.failure = error.localizedDescription
            await close()
        }
        return result
    }

    // MARK: Connection

    private func stayAwake() {
        closing?.cancel()
        closing = nil
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Remote") {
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
