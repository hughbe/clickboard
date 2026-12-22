import Synchronization

/// A queue of messages waiting to be sent, which merges pointer movements and scrolls that
/// pile up while the network is busy.
///
/// The phone produces a movement 60 times a second. When the connection can't keep up, sending
/// every one of them would make the pointer lag further and further behind. Instead,
/// consecutive movements that are still waiting are added together into one. The same goes
/// for a volume slider: only the last of several waiting volume changes is sent.
final class Outbox: Sendable {
    private let pending = Mutex<[ClientMessage]>([])
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation

    init() {
        (wakes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Adds a message to the end of the queue, merging it with the last message if both move
    /// the pointer or both scroll.
    func enqueue(_ message: ClientMessage) {
        pending.withLock { queue in
            if case .command(let new) = message,
               case .command(let last)? = queue.last,
               let merged = last.merged(with: new) {
                queue[queue.count - 1] = .command(merged)
            } else {
                queue.append(message)
            }
        }
        wake.yield()
    }

    /// Stops ``run(_:)`` once the messages already queued have been sent.
    func finish() {
        wake.finish()
    }

    /// The messages waiting to be sent, without removing them.
    var queued: [ClientMessage] {
        pending.withLock { $0 }
    }

    /// Sends queued messages in order until ``finish()`` is called or `send` throws.
    func run(_ send: @Sendable (ClientMessage) async throws -> Void) async throws {
        for await _ in wakes {
            try await drain(send)
        }
        try await drain(send)
    }

    private func drain(_ send: @Sendable (ClientMessage) async throws -> Void) async throws {
        while true {
            let batch = pending.withLock { queue in
                defer { queue.removeAll() }
                return queue
            }
            if batch.isEmpty { return }
            for message in batch {
                try await send(message)
            }
        }
    }
}

extension RemoteCommand {
    /// This command followed by `next` as a single command, if they can be combined.
    func merged(with next: RemoteCommand) -> RemoteCommand? {
        switch (self, next) {
        case let (.moveBy(dx1, dy1), .moveBy(dx2, dy2)):
            .moveBy(dx: dx1 + dx2, dy: dy1 + dy2)
        case let (.scroll(dx1, dy1), .scroll(dx2, dy2)):
            .scroll(dx: dx1 + dx2, dy: dy1 + dy2)
        case (.setVolume, .setVolume):
            next
        default:
            nil
        }
    }
}
