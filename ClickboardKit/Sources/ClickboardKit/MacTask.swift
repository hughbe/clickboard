import Communicate
import Foundation

/// An error with a message for the user.
public struct MacTaskError: LocalizedError, Sendable, Hashable {
    public var errorDescription: String?
    /// Whether trying again can't help.
    var isFinal = false

    public init(_ message: String) {
        errorDescription = message
    }

    init(final message: String) {
        errorDescription = message
        isFinal = true
    }
}

/// The address of a Mac that the user connected to by address, for networks where Bonjour doesn't work.
public struct SavedAddress: Codable, Sendable, Hashable {
    private static let key = "lastMacAddress"

    public var mac: PublicIdentity
    public var host: String
    public var port: UInt16

    public init(mac: PublicIdentity, host: String, port: UInt16) {
        self.mac = mac
        self.host = host
        self.port = port
    }

    /// Reads the address that was saved last.
    public init?(from defaults: UserDefaults) {
        guard let data = defaults.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        self = saved
    }

    func save(in defaults: UserDefaults?) {
        defaults?.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

/// A connection to a Mac for one task, such as running a button or sending files.
///
/// It works whether or not the remote is connected, and doesn't get in its way. Call ``close()`` when
/// the task is done.
@MainActor
public final class MacTask {
    private let connection: Connection
    private let macName: String
    private var lastID = 0
    private var reader: Task<Void, Never>?
    /// What the Mac answered to each command: `nil` if it worked, or a message for the user.
    private var answers: [Int: String?] = [:]
    /// Why there won't be any more answers.
    private var ending: MacTaskError?
    private var waiter: CheckedContinuation<Void, Never>?
    /// The file that is arriving.
    private var incoming: Incoming?
    /// When a piece of a file last arrived.
    private var lastPiece: ContinuousClock.Instant?

    private struct Incoming {
        let receiver: FileReceiver
        let progress: @MainActor (Double) -> Void
        /// Why the file can't be saved. The rest of its bytes are ignored.
        var failure: MacTaskError?
    }

    private init(_ connection: Connection, macName: String) {
        self.connection = connection
        self.macName = macName
        reader = Task { [weak self] in
            do {
                while let message = try await connection.receive() {
                    guard let self else { return }
                    if message.contentType == .data {
                        await receive(message.content)
                        continue
                    }
                    switch try? message.decode(ServerMessage.self) {
                    case .finished(let id, let failure), .fileReceived(let id, let failure):
                        answers.updateValue(failure, forKey: id)
                        wake()
                    default:
                        break
                    }
                }
            } catch {}
            self?.end()
        }
    }

    isolated deinit {
        reader?.cancel()
    }

    // MARK: Connecting

    /// Connects to a Mac that the phone has paired with, wherever the Mac is on the network.
    ///
    /// - Parameters:
    ///   - mac: The Mac.
    ///   - communicator: Finds the Mac and connects to it. It needs the identity that the Mac knows.
    ///   - trustedMacs: The Macs that the phone has paired with.
    ///   - address: Where to look if Bonjour doesn't find the Mac.
    ///   - searchTime: How long to look with Bonjour.
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public static func find(
        _ mac: TrustedDevice, using communicator: Communicator, trustedMacs: TrustedDevices, address: SavedAddress? = nil,
        searchTime: Duration = .seconds(4)
    ) async throws -> MacTask {
        if let peer = await peer(named: mac.name, using: communicator, within: searchTime) {
            return try await open(to: mac, trustedMacs: trustedMacs) { communicator.connect(to: peer) }
        }
        try Task.checkCancellation()
        guard let address, address.mac == mac.identity else {
            throw MacTaskError("Clickboard couldn’t find \(mac.name). Check that Clickboard is running on the Mac and that both devices are on the same network.")
        }
        return try await open(to: mac, trustedMacs: trustedMacs) { communicator.connect(host: address.host, port: address.port) }
    }

    private static func peer(named name: String, using communicator: Communicator, within time: Duration) async -> Peer? {
        await withTaskGroup(of: Peer?.self) { group in
            group.addTask {
                do {
                    for try await peers in communicator.browse() {
                        if let peer = peers.first(where: { $0.name == name }) { return peer }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: time)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    /// Opens a connection and checks that it reached `mac`. Never asks the user for a code.
    static func open(
        to mac: TrustedDevice, trustedMacs: TrustedDevices, within timeout: Duration = .seconds(8), dial: () -> Connection
    ) async throws -> MacTask {
        MacTask(try await connect(to: mac, for: .task, trustedMacs: trustedMacs, within: timeout, dial: dial), macName: mac.name)
    }

    /// Opens a connection and checks that it reached `mac`. Never asks the user for a code.
    ///
    /// - Parameter purpose: What to tell the Mac that the connection is for, or `nil` to do that later.
    static func connect(
        to mac: TrustedDevice, for purpose: ConnectionPurpose?, trustedMacs: TrustedDevices, within timeout: Duration = .seconds(8),
        dial: () -> Connection
    ) async throws -> Connection {
        let connection = dial()
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    guard try await connection.opened().identity == mac.identity else {
                        throw MacTaskError("A different device answered instead of \(mac.name).")
                    }
                    try await connection.pair(using: trustedMacs) { _ in throw PairingError.notTrusted }
                    if let purpose { try await connection.send(.clickboard(RemoteCommand.begin(purpose: purpose))) }
                }
                group.addTask {
                    // A connection that waits before it was ever ready can't reach the Mac.
                    for await state in connection.stateUpdates {
                        if case .waiting(let error) = state { throw error }
                    }
                    try await Task.sleep(for: timeout)
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw ProtocolError.handshakeTimedOut
                }
                try await group.next()
            }
        } catch {
            await connection.finish(timeout: .seconds(1))
            try Task.checkCancellation()
            throw switch error {
            case let error as MacTaskError: error
            case PairingError.notTrusted: MacTaskError(final: "\(mac.name) no longer recognizes this device. Open Clickboard and connect to it to pair again.")
            default: MacTaskError("Clickboard couldn’t connect to \(mac.name). Check that Clickboard is running on the Mac and that both devices are on the same network.")
            }
        }
        return connection
    }

    /// Whether the connection hasn't ended, as far as this device knows.
    public var isOpen: Bool { ending == nil }

    /// Says goodbye to the Mac. If a button is running, the Mac stops before its next step.
    public func close() async {
        await connection.close()
        // The reader ends when the Mac says goodbye too.
        let giveUp = Task {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            reader?.cancel()
        }
        await reader?.value
        giveUp.cancel()
    }

    // MARK: Tasks

    /// Runs a button, and returns when the Mac has carried out its steps.
    ///
    /// - Parameter timeout: How long the steps may take. After that, ``close()`` stops them.
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public func run(_ button: CustomButton, timeout: Duration = .seconds(20)) async throws {
        let id = nextID()
        try await send(.clickboard(RemoteCommand.run(steps: button.steps, onlyIn: button.onlyIn, id: id)))
        try await answer(to: id, within: timeout, late: "“\(button.title)” took too long, so the Mac stopped before its remaining steps.")
    }

    /// Opens a web link in the Mac's default browser.
    ///
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public func open(_ link: URL) async throws {
        let id = nextID()
        try await send(.clickboard(RemoteCommand.openLink(url: link, id: id)))
        try await answer(to: id, within: .seconds(15), late: "\(macName) didn’t say whether it opened the link.")
    }

    /// Sends a file, and returns when the Mac has saved it.
    ///
    /// - Parameters:
    ///   - url: The file. Its name on the Mac is the same, unless there is such a file already.
    ///   - progress: Called with how much of the file has been sent, from 0 to 1.
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public func send(fileAt url: URL, progress: (Double) -> Void = { _ in }) async throws {
        let file = try FileSource(url)
        let id = nextID()
        try await send(.clickboard(RemoteCommand.startFile(name: file.name, size: file.size, id: id)))
        // The Mac answers early if it can't save the file.
        while answers[id] == nil, let piece = try await file.next() {
            try Task.checkCancellation()
            try await send(.data(piece))
            progress(await file.progress)
        }
        try await answer(to: id, within: .seconds(60), late: "\(macName) didn’t say whether it saved “\(file.name)”.")
    }

    /// Gets a file that the Mac has offered, and saves it in a folder.
    ///
    /// - Parameter progress: Called with how much of the file has arrived, from 0 to 1.
    /// - Returns: Where the file is. Its name has a number if the name was taken.
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public func receive(
        _ file: OfferedFile, into folder: URL, progress: @escaping @MainActor (Double) -> Void = { _ in }
    ) async throws -> URL {
        do {
            let receiver = try FileReceiver(name: file.name, size: file.size, on: .phone)
            incoming = Incoming(receiver: receiver, progress: progress)
            defer { incoming = nil }
            do {
                let id = nextID()
                try await send(.clickboard(RemoteCommand.getFile(file: file.id, id: id)))
                try await answer(to: id, within: .seconds(30), late: "\(macName) stopped sending “\(file.name)”.")
                if let failure = incoming?.failure { throw failure }
                guard await receiver.isComplete else { throw MacTaskError("Only part of “\(file.name)” arrived.") }
                let url = try await receiver.save(in: folder)
                try? await send(.clickboard(RemoteCommand.fileSaved(file: file.id, failure: nil)))
                return url
            } catch {
                await receiver.discard()
                throw error
            }
        } catch let error as MacTaskError {
            try? await send(.clickboard(RemoteCommand.fileSaved(file: file.id, failure: error.localizedDescription)))
            throw error
        }
    }

    private func nextID() -> Int {
        lastID += 1
        return lastID
    }

    private func send(_ message: @autoclosure () throws -> Message) async throws {
        do {
            try await connection.send(message())
        } catch {
            try Task.checkCancellation()
            throw ending ?? lost
        }
    }

    // MARK: Answers

    private var lost: MacTaskError { MacTaskError("The connection to \(macName) was lost.") }

    /// Saves a piece of a file. The next message waits for this, so that a fast network can't fill the memory.
    private func receive(_ piece: Data) async {
        guard let incoming, incoming.failure == nil else { return }
        lastPiece = .now
        do {
            try await incoming.receiver.append(piece)
            incoming.progress(await incoming.receiver.progress)
        } catch {
            self.incoming?.failure = error as? MacTaskError ?? MacTaskError(error.localizedDescription)
        }
    }

    /// Waits for the Mac's answer, and throws if the command failed.
    ///
    /// - Parameter timeout: How long to wait after the command, or after the last piece of a file.
    private func answer(to id: Int, within timeout: Duration, late: String) async throws {
        lastPiece = nil
        let start = ContinuousClock.now
        let alarm = Task {
            while true {
                let deadline = (lastPiece ?? start) + timeout
                if deadline <= .now { break }
                guard (try? await Task.sleep(until: deadline)) != nil else { return }
            }
            answers.updateValue(late, forKey: id)
            wake()
        }
        defer { alarm.cancel() }
        while true {
            try Task.checkCancellation()
            if let answer = answers.removeValue(forKey: id) {
                if let failure = answer { throw MacTaskError(failure) }
                return
            }
            if let ending { throw ending }
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiter = $0 }
            } onCancel: {
                Task { @MainActor in self.wake() }
            }
        }
    }

    private func wake() {
        waiter?.resume()
        waiter = nil
    }

    private func end() {
        ending = lost
        wake()
    }
}
