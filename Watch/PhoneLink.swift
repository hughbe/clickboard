import Observation
import WatchConnectivity
import WatchKit

/// Sends taps to the iPhone, which passes them on to the Mac.
@Observable
final class PhoneLink: NSObject {
    enum Result {
        case waiting
        /// The Mac did it. The time runs from the tap until the Mac's answer reached the Watch.
        case done(seconds: Double, reply: WatchReply)
        case failed(String)
    }

    private(set) var content = WatchContent()
    /// What became of the last tap.
    private(set) var result: Result?
    @ObservationIgnored private var lastTap = 0

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ command: WatchCommand) {
        lastTap += 1
        let tap = lastTap, start = ContinuousClock.now
        result = .waiting
        WKInterfaceDevice.current().play(.click)
        Task {
            let result: Result
            do {
                let reply = try JSONDecoder().decode(WatchReply.self, from: await Self.ask(JSONEncoder().encode(command)))
                result = reply.failure.map(Result.failed) ?? .done(seconds: (ContinuousClock.now - start) / .seconds(1), reply: reply)
            } catch let error as WCError where error.code == .notReachable {
                result = .failed("Your iPhone can’t be reached. Keep it nearby.")
            } catch {
                result = .failed(error.localizedDescription)
            }
            if case .failed = result { WKInterfaceDevice.current().play(.failure) }
            // A later tap shows its own result.
            if tap == lastTap { self.result = result }
        }
    }

    private static func ask(_ message: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            WCSession.default.sendMessageData(
                message, replyHandler: { continuation.resume(returning: $0) }, errorHandler: { continuation.resume(throwing: $0) }
            )
        }
    }

    private func show(_ data: Data?) {
        guard let data, let content = try? JSONDecoder().decode(WatchContent.self, from: data) else { return }
        self.content = content
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        let data = session.receivedApplicationContext[WatchContent.contextKey] as? Data
        Task { @MainActor in show(data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let data = context[WatchContent.contextKey] as? Data
        Task { @MainActor in show(data) }
    }
}
