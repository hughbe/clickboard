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
    /// Reads the clipboard. The computer may ask its user first.
    ///
    /// - Throws: An error whose description is shown to the user on the phone.
    func clipboard() async throws -> ClipboardItem
    /// Replaces what is on the clipboard.
    ///
    /// - Throws: An error whose description is shown to the user on the phone.
    func setClipboard(_ item: ClipboardItem) throws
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
    /// A paired phone that is connected now.
    public struct Client: Identifiable, Sendable, Hashable {
        public var id: Connection.ID
        public var name: String
        /// Which of the trusted devices this is.
        public var deviceID: TrustedDevice.ID
    }

    /// The name that phones show for this Mac.
    public let name: String
    /// Lets in the phones that have paired, and has the codes to show for new ones.
    public let pairing: PairingHost
    public private(set) var listenerState: Communicator.HostingState?
    /// The paired phones that are connected now.
    public private(set) var clients: [Client] = []

    private let identity: DeviceIdentity
    private let host: any HostController
    private let port: UInt16?
    private let advertise: Bool
    private var listener: Task<Void, Never>?
    /// Counts calls to start and stop, so that a listener that was stopped can't change the
    /// state of one that started after it.
    private var listenerRun = 0
    /// The open connections and the tasks serving them, for closing one early.
    private var sessions: [Connection.ID: (connection: Connection, task: Task<Void, any Error>)] = [:]

    /// The steps that are being carried out. Only one button runs at a time, because its steps depend
    /// on which app is in front.
    private var run: (client: Connection.ID, id: Int, task: Task<Void, Never>)?

    /// Creates a server. Call ``start()`` to accept connections.
    ///
    /// - Parameters:
    ///   - name: The name that phones show for this Mac.
    ///   - identity: The key that phones recognize this Mac by. Use the same one each time, or
    ///     phones have to pair again.
    ///   - host: What carries out commands.
    ///   - trustedDevices: The phones that have paired.
    ///   - port: The TCP port to listen on. Defaults to one the system picks.
    ///   - advertise: Whether to advertise the service with Bonjour.
    public init(
        name: String,
        identity: DeviceIdentity,
        host: any HostController,
        trustedDevices: TrustedDevices,
        port: UInt16? = nil,
        advertise: Bool = true
    ) {
        self.name = name
        self.identity = identity
        self.host = host
        pairing = PairingHost(trustedDevices: trustedDevices)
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
                try await communicator.host(advertise: advertise, port: port) { state in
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

    /// Tells the connected phones that the Mac is closing their connections, and waits until they
    /// know. A phone whose connection ends in any other way tries to connect again.
    ///
    /// Takes at most two seconds, because a phone may have left the network.
    public func disconnectAll() async {
        let ending = Array(sessions.values)
        let goodbyes = Task {
            await withTaskGroup { group in
                for session in ending {
                    group.addTask {
                        await session.connection.close()
                        _ = await session.task.result
                    }
                }
            }
        }
        let timeout = Task {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            goodbyes.cancel()
            ending.forEach { $0.task.cancel() }
        }
        await goodbyes.value
        timeout.cancel()
    }

    /// Forgets a paired phone and closes its connection if it is connected now.
    public func forget(_ device: TrustedDevice) {
        pairing.trustedDevices.remove(device)
        for client in clients where client.deviceID == device.id {
            sessions[client.id]?.task.cancel()
        }
    }

    // MARK: Connections

    /// Serves a connection in a task of its own, so that ``forget(_:)`` can end it without
    /// stopping the listener.
    private func runSession(on connection: Connection) async throws {
        let session = Task { try await self.serve(connection) }
        sessions[connection.id] = (connection, session)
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
        let device = try await pairing.admit(connection)
        // The user may have forgotten the phone while it was being let in.
        guard pairing.trustedDevices.contains(device.identity) else { return }
        // The phone has connected again, perhaps before this Mac noticed that it had gone. Ending the
        // earlier session also releases a mouse button that the phone was holding down.
        for client in clients where client.deviceID == device.id {
            sessions[client.id]?.task.cancel()
        }
        clients.append(Client(id: connection.id, name: device.name, deviceID: device.id))
        var statusUpdates: Task<Void, Never>?
        var heldButtons: Set<MouseButton> = []
        defer {
            statusUpdates?.cancel()
            stopRun(for: connection.id)
            // A phone that leaves in the middle of a drag must not leave the button down.
            for button in heldButtons {
                Task { try? await host.perform(.mouse(button: button, action: .release)) }
            }
            clients.removeAll { $0.id == connection.id }
        }

        statusUpdates = try await welcome(connection)
        for try await message in connection.messages {
            guard let command = try? message.decode(RemoteCommand.self) else { continue }
            switch command {
            case .mouse(let button, .press): heldButtons.insert(button)
            case .mouse(let button, .release): heldButtons.remove(button)
            default: break
            }
            switch command {
            case .openApp, .activateApp:
                // Opening an app can take seconds. The pointer must keep moving meanwhile.
                Task { await perform(command, for: connection) }
            case .run(let steps, let id):
                await start(steps, id: id, for: connection)
            case .stop(let id):
                stopRun(for: connection.id, id: id)
            case .getClipboard(let id):
                // This can wait for the user too, and it takes time to make a large picture smaller.
                Task {
                    await answer(id, on: connection) { .item(try await host.clipboard().preparedForSending()) }
                }
            case .setClipboard(let item, let id):
                await answer(id, on: connection) {
                    try host.setClipboard(item)
                    return .stored
                }
            default:
                await perform(command, for: connection)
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

    /// Starts carrying out the steps of a button, and tells the phone when they are done.
    private func start(_ steps: [CustomButton.Step], id: Int, for connection: Connection) async {
        guard run == nil else {
            let failure = "The Mac is still carrying out the steps of another button. Try again when it has finished."
            try? await connection.send(.clickboard(ServerMessage.finished(id: id, failure: failure)))
            return
        }
        let task = Task {
            var failure: String?
            do {
                try await StepRunner(host: host).run(steps)
            } catch {
                failure = error.localizedDescription
            }
            // Whoever cancelled this has already cleared `run`, which may belong to another button now.
            guard !Task.isCancelled else { return }
            run = nil
            try? await connection.send(.clickboard(ServerMessage.finished(id: id, failure: failure)))
        }
        run = (connection.id, id, task)
    }

    /// Stops the steps that a phone started before the next one.
    ///
    /// - Parameter id: Which command to stop, or `nil` for any.
    private func stopRun(for client: Connection.ID, id: Int? = nil) {
        guard let run, run.client == client, id == nil || id == run.id else { return }
        run.task.cancel()
        self.run = nil
    }

    /// Tells the phone what became of a clipboard command.
    private func answer(_ id: Int, on connection: Connection, with reply: () async throws -> ClipboardReply) async {
        let result: ClipboardReply
        do {
            result = try await reply()
        } catch {
            result = .failed(message: error.localizedDescription)
        }
        try? await connection.send(.clickboard(ServerMessage.clipboard(result, id: id)))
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
}
