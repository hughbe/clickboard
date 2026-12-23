import Synchronization

/// A queue of commands waiting to be sent, which merges pointer movements and scrolls that
/// pile up while the network is busy.
///
/// The phone produces a movement 60 times a second. When the connection can't keep up, sending
/// every one of them would make the pointer lag further and further behind. Instead,
/// consecutive movements that are still waiting are added together into one. The same goes
/// for a volume slider: only the last of several waiting volume changes is sent.
final class Outbox: Sendable {
    private let pending = Mutex<[RemoteCommand]>([])
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation

    init() {
        (wakes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Adds a command to the end of the queue, merging it with the last command if both move
    /// the pointer or both scroll.
    func enqueue(_ command: RemoteCommand) {
        pending.withLock { queue in
            if let merged = queue.last?.merged(with: command) {
                queue[queue.count - 1] = merged
            } else {
                queue.append(command)
            }
        }
        wake.yield()
    }

    /// Stops ``run(_:)`` once the commands already queued have been sent.
    func finish() {
        wake.finish()
    }

    /// The commands waiting to be sent, without removing them.
    var queued: [RemoteCommand] {
        pending.withLock { $0 }
    }

    /// Sends queued commands in order until ``finish()`` is called or `send` throws.
    func run(_ send: @Sendable (RemoteCommand) async throws -> Void) async throws {
        for await _ in wakes {
            try await drain(send)
        }
        try await drain(send)
    }

    private func drain(_ send: @Sendable (RemoteCommand) async throws -> Void) async throws {
        while true {
            let batch = pending.withLock { queue in
                defer { queue.removeAll() }
                return queue
            }
            if batch.isEmpty { return }
            for command in batch {
                try await send(command)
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
        case (.setVolume, .setVolume), (.soundReceived, .soundReceived), (.moveTo, .moveTo):
            next
        default:
            nil
        }
    }
}
