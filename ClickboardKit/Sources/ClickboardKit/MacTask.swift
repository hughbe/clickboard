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
    /// The size of the pieces that a file is sent in. It must fit in ``Clickboard/maximumMessageSize``.
    private static let pieceSize = 1 << 20

    private let connection: Connection
    private let macName: String
    private var lastID = 0
    private var reader: Task<Void, Never>?
    /// What the Mac answered to each command: `nil` if it worked, or a message for the user.
    private var answers: [Int: String?] = [:]
    /// Why there won't be any more answers.
    private var ending: MacTaskError?
    private var waiter: CheckedContinuation<Void, Never>?

    private init(_ connection: Connection, macName: String) {
        self.connection = connection
        self.macName = macName
        reader = Task { [weak self] in
            do {
                while let message = try await connection.receive() {
                    guard let self else { return }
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
        let file: FileHandle, size: Int
        do {
            file = try FileHandle(forReadingFrom: url)
            size = Int(try file.seekToEnd())
            try file.seek(toOffset: 0)
        } catch {
            throw MacTaskError("Clickboard can’t read “\(url.lastPathComponent)”.")
        }
        defer { try? file.close() }

        let id = nextID()
        try await send(.clickboard(RemoteCommand.startFile(name: url.lastPathComponent, size: size, id: id)))
        var sent = 0
        // The Mac answers early if it can't save the file.
        while sent < size, answers[id] == nil {
            try Task.checkCancellation()
            guard let piece = try? await Self.read(min(Self.pieceSize, size - sent), from: file), !piece.isEmpty else {
                throw MacTaskError("Clickboard can’t read “\(url.lastPathComponent)”.")
            }
            try await send(.data(piece))
            sent += piece.count
            progress(Double(sent) / Double(size))
        }
        try await answer(to: id, within: .seconds(60), late: "\(macName) didn’t say whether it saved “\(url.lastPathComponent)”.")
    }

    @concurrent
    private static func read(_ count: Int, from file: FileHandle) async throws -> Data? {
        try file.read(upToCount: count)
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

    /// Waits for the Mac's answer, and throws if the command failed.
    private func answer(to id: Int, within timeout: Duration, late: String) async throws {
        let alarm = Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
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
