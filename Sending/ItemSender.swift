import ClickboardKit
import Foundation
import Observation

/// Sends files and links to a Mac one after another, and keeps track of what became of each.
@Observable
final class ItemSender {
    /// Something to send.
    struct Item: Identifiable {
        enum State: Equatable {
            case waiting
            case sending(Double)
            case sent
            case failed(String)
        }

        enum Content {
            /// A file to save on the Mac. `whenDone` is called when the file is no longer needed.
            case file(URL, whenDone: () -> Void)
            /// A web link to open on the Mac.
            case link(URL)
        }

        /// The symbol for a web link.
        static let linkSymbol = "link"

        let id = UUID()
        var name: String
        var symbol: String
        var state = State.waiting
        var isLink: Bool { symbol == Self.linkSymbol }
        /// Gets the item from the app or library that has it, which can take a while.
        let load: () async throws -> Content

        init(name: String, symbol: String, load: @escaping () async throws -> Content) {
            self.name = name
            self.symbol = symbol
            self.load = load
        }
    }

    private(set) var items: [Item] = []
    /// Why nothing could be sent, as a message for the user.
    private(set) var failure: String?
    /// How many times everything has been sent.
    private(set) var successes = 0
    /// Whether the connection to the Mac is still being opened.
    private(set) var isConnecting = false
    private var sending: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?

    var isSending: Bool { sending != nil }

    /// Sends the items over a connection that `connect` opens.
    func send(_ items: [Item], connect: @escaping () async throws -> MacTask) {
        guard sending == nil, !items.isEmpty else { return }
        self.items = items
        for index in self.items.indices { self.items[index].state = .waiting }
        failure = nil
        isConnecting = true
        sending = Task {
            defer {
                sending = nil
                isConnecting = false
            }
            do {
                let task = try await connect()
                isConnecting = false
                // Closing waits for the Mac, and the screen shouldn't.
                defer { closing = Task { await task.close() } }
                for index in items.indices where !Task.isCancelled {
                    await send(at: index, using: task)
                }
            } catch {
                if !(error is CancellationError) { failure = error.localizedDescription }
            }
            for index in self.items.indices where self.items[index].state != .sent {
                if case .failed = self.items[index].state { continue }
                self.items[index].state = .failed("Not sent")
            }
            if self.items.allSatisfy({ $0.state == .sent }) { successes += 1 }
        }
    }

    /// Stops sending. The Mac discards a file that hasn't arrived completely.
    func stop() {
        sending?.cancel()
    }

    /// Stops sending, and returns when the Mac knows.
    func close() async {
        stop()
        await sending?.value
        await closing?.value
    }

    private func send(at index: Int, using task: MacTask) async {
        items[index].state = .sending(0)
        do {
            switch try await items[index].load() {
            case .file(let url, let whenDone):
                defer { whenDone() }
                items[index].name = url.lastPathComponent
                try await task.send(fileAt: url) { items[index].state = .sending($0) }
            case .link(let url):
                try await task.open(url)
            }
            items[index].state = .sent
        } catch is CancellationError {
            // `send(_:connect:)` marks what wasn't sent.
        } catch {
            items[index].state = .failed(error.localizedDescription)
        }
    }
}

/// A copy of a file that the system is about to delete.
nonisolated struct TemporaryCopy {
    let url: URL

    init(of file: URL) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }

    func delete() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
