import ClickboardKit
import Communicate
import Foundation
import Observation

/// Carries out commands on the computer the server runs on.
///
/// ``MacHostController`` is the real implementation. Tests use one that records commands.
@MainActor
public protocol HostController: AnyObject {
    /// Carries out a command.
    ///
    /// - Throws: An error whose description is shown to the user on the phone.
    func perform(_ command: RemoteCommand) async throws
    /// The current volume and running apps.
    func status() -> ServerStatus
    /// The apps the phone can open.
    func installedApps() async -> [InstalledApp]
    /// A running app's icon as PNG data, 64 pixels square.
    func icon(forProcess processID: Int32) -> Data?
    /// A stream that yields whenever ``status()`` may have changed.
    func statusChanges() -> AsyncStream<Void>
}

/// An error a ``HostController`` throws, with a message for the user.
public struct HostError: LocalizedError, Sendable {
    public var errorDescription: String?

    public init(_ message: String) {
        errorDescription = message
    }
}

/// Publishes the Clickboard service, pairs phones and passes their commands to a
/// ``HostController``.
@Observable
@MainActor
public final class RemoteServer {
    /// A phone that is connected now.
    public struct Client: Identifiable, Sendable, Hashable {
        public var id: Connection.ID
        public var name: String
        /// The paired device this is, once the server has let the phone in.
        public var deviceID: PairedDevice.ID?

        public var isAuthenticated: Bool { deviceID != nil }
    }

    /// A phone waiting for the user to type `code` on it.
    public struct PairingRequest: Identifiable, Sendable, Hashable {
        public var id: Connection.ID
        public var deviceName: String
        public var code: String
    }

    /// How many wrong codes a phone may send before the server closes the connection.
    public static let pairingAttempts = Clickboard.pairingAttempts
    /// How many wrong codes the server accepts from all phones together within
    /// ``wrongCodePeriod``. After that it stops pairing for a while, so that a program on the
    /// network can't reconnect and guess until it finds a code.
    public static let wrongCodeLimit = 10
    public static let wrongCodePeriod = Duration.seconds(600)
    /// How many phones may wait for a code at once.
    public static let pairingRequestLimit = 3

    /// The name that phones show for this Mac.
    public let name: String
    public let pairing: PairingStore
    public private(set) var listenerState: Communicator.ListenerState?
    public private(set) var clients: [Client] = []
    public private(set) var pairingRequests: [PairingRequest] = []

    private let identity: DeviceIdentity
    private let host: any HostController
    private let port: UInt16?
    private let advertise: Bool
    private var listener: Task<Void, Never>?
    /// Counts calls to start and stop, so that a listener that was stopped can't change the
    /// state of one that started after it.
    private var listenerRun = 0
    private var wrongCodes: [ContinuousClock.Instant] = []
    /// The task serving each connection, for closing one early.
    private var sessions: [Connection.ID: Task<Void, any Error>] = [:]

    /// Creates a server. Call ``start()`` to accept connections.
    ///
    /// - Parameters:
    ///   - name: The name that phones show for this Mac.
    ///   - identity: The key that phones recognize this Mac by. Use the same one each time, or
    ///     phones have to pair again.
    ///   - host: What carries out commands.
    ///   - pairing: The phones that have paired.
    ///   - port: The TCP port to listen on. Defaults to one the system picks.
    ///   - advertise: Whether to publish the service with Bonjour.
    public init(
        name: String,
        identity: DeviceIdentity,
        host: any HostController,
        pairing: PairingStore,
        port: UInt16? = nil,
        advertise: Bool = true
    ) {
        self.name = name
        self.identity = identity
        self.host = host
        self.pairing = pairing
        self.port = port
        self.advertise = advertise
    }

    public var isRunning: Bool { listener != nil }

    /// The port the server listens on, once it is ready.
    public var listeningPort: UInt16? {
        if case .ready(let port) = listenerState { port } else { nil }
    }

    /// Starts accepting connections.
    public func start() {
        guard listener == nil else { return }
        let communicator = Communicator(
            serviceType: Clickboard.serviceType,
            name: name,
            identity: identity,
            maximumMessageSize: Clickboard.maximumMessageSize
        )
        listenerRun += 1
        let run = listenerRun
        listener = Task {
            do {
                try await communicator.publish(advertise: advertise, port: port) { state in
                    Task { @MainActor in
                        if self.listenerRun == run { self.listenerState = state }
                    }
                } handler: { connection in
                    try await self.runSession(on: connection)
                }
            } catch {
                // The listener failed. `listenerState` already says why.
            }
            if self.listenerRun == run { self.listener = nil }
        }
    }

    /// Stops accepting connections and closes the ones that are open.
    public func stop() {
        listenerRun += 1
        listener?.cancel()
        listener = nil
        listenerState = nil
    }

    /// Forgets a paired phone and closes its connection if it is connected now.
    public func forget(_ device: PairedDevice) {
        pairing.remove(device)
        for client in clients where client.deviceID == device.id {
            sessions[client.id]?.cancel()
        }
    }

    // MARK: Connections

    /// Serves a connection in a task of its own, so that ``forget(_:)`` can end it without
    /// stopping the listener.
    private func runSession(on connection: Connection) async throws {
        let session = Task { try await self.serve(connection) }
        sessions[connection.id] = session
        defer { sessions[connection.id] = nil }
        try await withTaskCancellationHandler {
            do {
                try await session.value
            } catch is CancellationError where !Task.isCancelled {
                // Only this session was cancelled. Return, which closes its connection.
            }
        } onCancel: {
            session.cancel()
        }
    }

    private func serve(_ connection: Connection) async throws {
        let phone = try await connection.opened()
        var client = Client(id: connection.id, name: String(phone.name.prefix(64)))
        clients.append(client)
        var statusUpdates: Task<Void, Never>?
        var heldButtons: Set<MouseButton> = []
        defer {
            statusUpdates?.cancel()
            // A phone that leaves in the middle of a drag must not leave the button down.
            for button in heldButtons {
                Task { try? await host.perform(.mouse(button: button, action: .release)) }
            }
            clients.removeAll { $0.id == connection.id }
            pairingRequests.removeAll { $0.id == connection.id }
        }

        var attemptsLeft = Self.pairingAttempts
        var proof: CodeExchange.Proof?
        for try await message in connection.messages {
            guard let decoded = try? message.decode(ClientMessage.self) else { continue }
            switch decoded {
            case .resume:
                guard !client.isAuthenticated else { continue }
                if let device = pairing.recognize(phone.identity, name: client.name) {
                    client.deviceID = device.id
                    update(client)
                    statusUpdates = try await welcome(connection)
                } else {
                    guard try await requestPairing(on: connection, from: client) else { return }
                }
            case .requestPairing:
                guard !client.isAuthenticated else { continue }
                guard try await requestPairing(on: connection, from: client) else { return }
            case .pairingShare(let share):
                guard let request = pairingRequests.first(where: { $0.id == connection.id }) else { continue }
                guard attemptsLeft > 0 else { return }
                // Count the attempt now. A phone that hangs up or starts again before it sends
                // its proof may have used this one to test a guess.
                attemptsLeft -= 1
                wrongCodes.append(.now)
                let exchange = try await connection.codeExchange(code: request.code, role: .showsCode)
                proof = try exchange.proof(for: share)
                try await connection.send(.clickboard(ServerMessage.pairingShare(value: exchange.share)))
            case .pairingProof(let value):
                guard let checking = proof else { continue }
                proof = nil
                guard checking.matches(value) else {
                    try await connection.send(.clickboard(ServerMessage.pairingFailed(attemptsLeft: attemptsLeft)))
                    if attemptsLeft == 0 { return }
                    continue
                }
                // The attempt that was counted turned out to be right.
                if !wrongCodes.isEmpty { wrongCodes.removeLast() }
                pairingRequests.removeAll { $0.id == connection.id }
                client.deviceID = pairing.add(name: client.name, identity: phone.identity).id
                update(client)
                try await connection.send(.clickboard(ServerMessage.paired(proof: checking.value)))
                statusUpdates = try await welcome(connection)
            case .command(let command):
                // A phone that sends commands before pairing is not a Clickboard app.
                guard client.isAuthenticated else { return }
                switch command {
                case .mouse(let button, .press): heldButtons.insert(button)
                case .mouse(let button, .release): heldButtons.remove(button)
                default: break
                }
                switch command {
                case .openApp, .activateApp:
                    // Opening an app can take seconds. The pointer must keep moving meanwhile.
                    Task { await perform(command, for: connection) }
                default:
                    await perform(command, for: connection)
                }
            }
        }
    }

    /// Carries out a command, and tells the phone if that fails.
    private func perform(_ command: RemoteCommand, for connection: Connection) async {
        do {
            try await host.perform(command)
        } catch {
            try? await connection.send(.clickboard(ServerMessage.commandFailed(message: error.localizedDescription)))
        }
    }

    /// Shows a code for the phone's user to type.
    ///
    /// - Returns: Whether the phone may pair. If not, the connection should be closed.
    private func requestPairing(on connection: Connection, from client: Client) async throws -> Bool {
        if !pairingRequests.contains(where: { $0.id == connection.id }) {
            wrongCodes.removeAll { ContinuousClock.now - $0 > Self.wrongCodePeriod }
            guard wrongCodes.count < Self.wrongCodeLimit, pairingRequests.count < Self.pairingRequestLimit else {
                try await connection.send(.clickboard(ServerMessage.pairingUnavailable))
                return false
            }
            pairingRequests.append(PairingRequest(id: connection.id, deviceName: client.name, code: PairingStore.makeCode()))
        }
        try await connection.send(.clickboard(ServerMessage.pairingRequired))
        return true
    }

    /// Tells the phone it may send commands, then sends the status whenever it changes.
    private func welcome(_ connection: Connection) async throws -> Task<Void, Never> {
        try await connection.send(.clickboard(ServerMessage.welcome(installedApps: await host.installedApps())))
        let changes = host.statusChanges()
        return Task {
            var last = self.host.status()
            var sentIcons = Set(last.runningApps.map(\.processID))
            do {
                try await self.send(last, withIconsFor: sentIcons, on: connection)
                for await _ in changes {
                    let status = self.host.status()
                    guard status != last else { continue }
                    last = status
                    let running = Set(status.runningApps.map(\.processID))
                    try await self.send(status, withIconsFor: running.subtracting(sentIcons), on: connection)
                    sentIcons = running
                }
            } catch {
                // The connection failed. The task that receives from it ends the session.
            }
        }
    }

    /// Sends the status, and the icons of the apps the phone hasn't seen yet. Icons are most of
    /// the data, so each is sent only once.
    private func send(_ status: ServerStatus, withIconsFor newApps: Set<Int32>, on connection: Connection) async throws {
        try await connection.send(.clickboard(ServerMessage.status(status)))
        let icons = newApps.sorted().compactMap { processID in
            host.icon(forProcess: processID).map { AppIcon(processID: processID, png: $0) }
        }
        if !icons.isEmpty {
            try await connection.send(.clickboard(ServerMessage.appIcons(icons)))
        }
    }

    private func update(_ client: Client) {
        if let index = clients.firstIndex(where: { $0.id == client.id }) {
            clients[index] = client
        }
    }
}
