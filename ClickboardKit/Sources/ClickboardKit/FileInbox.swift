import Foundation
import Observation

/// Receives the files that the user sends from the Mac, one after the other.
@Observable
@MainActor
public final class FileInbox {
    public struct Item: Identifiable, Sendable, Hashable {
        public enum State: Sendable, Hashable {
            case waiting
            /// How much has arrived, from 0 to 1.
            case receiving(Double)
            /// Where the file is.
            case saved(URL)
            /// The message is written for the user.
            case failed(String)
        }

        public let file: OfferedFile
        public internal(set) var state = State.waiting
        public var id: UUID { file.id }
    }

    /// The files, oldest first, until ``RemoteClient/clearInbox()`` removes them.
    public private(set) var items: [Item] = []

    private let folder: URL
    private var work: Task<Void, Never>?

    /// - Parameter folder: Where to save the files. It is created when it is needed.
    public init(folder: URL) {
        self.folder = folder
    }

    /// Whether files are still on their way.
    public var isReceiving: Bool { work != nil }

    /// Receives a file after the ones that are already on their way.
    ///
    /// - Parameter connect: Opens a connection to the Mac. The files that arrive together share it.
    public func add(_ file: OfferedFile, connect: @escaping @MainActor () async throws -> MacTask) {
        if let index = items.firstIndex(where: { $0.id == file.id }) {
            // The Mac offers a file again after the phone connected again and hadn't asked for it.
            guard case .failed = items[index].state else { return }
            items[index].state = .waiting
        } else {
            items.append(Item(file: file))
        }
        guard work == nil else { return }
        work = Task {
            await receiveAll(connect)
            // `clear` may have started a new list meanwhile.
            if !Task.isCancelled { work = nil }
        }
    }

    /// Forgets the list and stops receiving. Files that have been saved stay where they are.
    func clear() {
        work?.cancel()
        work = nil
        items = []
    }

    private func receiveAll(_ connect: @MainActor () async throws -> MacTask) async {
        var connection: MacTask?
        while !Task.isCancelled, let item = items.first(where: { $0.state == .waiting }) {
            set(.receiving(0), for: item.id)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let task: MacTask
                if let connection, connection.isOpen { task = connection } else { task = try await connect() }
                connection = task
                let url = try await task.receive(item.file, into: folder) { self.set(.receiving($0), for: item.id) }
                set(.saved(url), for: item.id)
            } catch {
                // This does nothing if the user has cleared the list.
                set(.failed(error.localizedDescription), for: item.id)
            }
        }
        // Not in this task, which may have been cancelled. The Mac should still hear a goodbye.
        if let connection { Task { await connection.close() } }
    }

    private func set(_ state: Item.State, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
    }
}
