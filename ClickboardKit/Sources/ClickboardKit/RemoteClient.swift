import Communicate
import Foundation
import Observation

/// The iPhone's connection to a Mac, and what the Mac has told it.
///
/// Views call ``send(_:)`` without waiting. Commands are sent in order from a single task, and
/// pointer movements that pile up while the network is busy are merged.
@Observable
@MainActor
public final class RemoteClient {
    public enum State: Equatable, Sendable {
        case disconnected
        /// Connecting, or connected and proving that this phone paired before.
        case connecting(name: String)
        /// The Mac is showing a pairing code for the user to type in. `attemptsLeft` is set
        /// after a wrong code.
        case pairing(ServerInfo, attemptsLeft: Int?)
        /// Ready for commands.
        case connected(ServerInfo)

        /// The name of the Mac, if there is one.
        public var name: String? {
            switch self {
            case .disconnected: nil
            case .connecting(let name): name
            case .pairing(let server, _), .connected(let server): server.name
            }
        }
    }

    public private(set) var state = State.disconnected
    /// The Mac's volume and running apps.
    public private(set) var status = ServerStatus()
    /// The icons of the Mac's running apps as PNG data, by process ID.
    public private(set) var appIcons: [Int32: Data] = [:]
    /// The apps the Mac can open.
    public private(set) var installedApps: [InstalledApp] = []
    /// A message for the user after a connection fails, drops or a command fails.
    public var alert: String?

    /// The communicator used to find Macs and connect to them.
    public let communicator: Communicator
    private let tokens: any TokenStore

    private var connection: Connection?
    private var server: ServerInfo?
    private var sentToken = false
    private var outbox: Outbox?
    /// The tasks that run the current connection. They keep it alive.
    private var tasks: [Task<Void, Never>] = []

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - name: The name Macs show for this phone.
    ///   - tokens: Where to keep the tokens from pairing.
    public init(name: String, tokens: any TokenStore = KeychainTokenStore()) {
        communicator = Communicator(
            serviceType: Clickboard.serviceType,
            name: name,
            maximumMessageSize: Clickboard.maximumMessageSize
        )
        self.tokens = tokens
    }

    public var isConnected: Bool {
        if case .connected = state { true } else { false }
    }

    /// Connects to a Mac found with Bonjour, replacing any current connection.
    public func connect(to peer: Peer) {
        start(communicator.connect(to: peer), name: peer.name)
    }

    /// Connects to a Mac by its address, replacing any current connection.
    public func connect(host: String, port: UInt16, name: String? = nil) {
        start(communicator.connect(host: host, port: port), name: name ?? host)
    }

    /// Sends the pairing code that the Mac shows.
    public func pair(code: String) {
        outbox?.enqueue(.pair(code: code))
    }

    /// Queues a command. Does nothing until the Mac has accepted this phone.
    public func send(_ command: RemoteCommand) {
        guard isConnected else { return }
        outbox?.enqueue(.command(command))
    }

    /// Sends the commands that are still queued, says goodbye to the Mac and forgets the
    /// connection.
    public func disconnect() {
        reset()
    }

    /// Forgets the token for a Mac, so the next connection asks for a pairing code.
    public func forgetPairing(with server: ServerInfo) {
        tokens.removeToken(for: server.id)
    }

    // MARK: Connection

    private func start(_ connection: Connection, name: String) {
        disconnect()
        self.connection = connection
        let outbox = Outbox()
        self.outbox = outbox
        state = .connecting(name: name)
        alert = nil

        let watching = Task {
            for await state in connection.stateUpdates {
                guard case .waiting(let error) = state else { continue }
                // A connection that waits before it was ever ready can't reach the Mac.
                // Give up rather than leave the user watching a spinner.
                self.end(connection, error: error)
                break
            }
        }

        let sending = Task {
            do {
                try await outbox.run { message in
                    try await connection.send(.clickboard(message))
                }
            } catch {
                self.end(connection, error: error)
            }
            // Everything that was queued has been sent, or can't be.
            await connection.close()
        }

        let receiving = Task {
            do {
                for try await message in connection.messages {
                    guard let decoded = try? message.decode(ServerMessage.self) else { continue }
                    self.receive(decoded, on: connection)
                }
                self.end(connection, error: nil)
                await connection.finish(timeout: .seconds(3))
            } catch {
                self.end(connection, error: error)
            }
        }

        tasks = [watching, sending, receiving]

        Task {
            // Give up on a connection that never gets as far as the Mac's hello.
            try? await Task.sleep(for: .seconds(15))
            if connection === self.connection, case .connecting = self.state {
                self.end(connection, error: CancellationError())
            }
        }
    }

    private func receive(_ message: ServerMessage, on connection: Connection) {
        guard connection === self.connection else { return }
        switch message {
        case .hello(let server):
            self.server = server
            if let token = tokens.token(for: server.id) {
                sentToken = true
                outbox?.enqueue(.authenticate(token: token))
            } else {
                outbox?.enqueue(.requestPairing)
            }
        case .pairingRequired:
            guard let server else { return }
            if sentToken {
                // The Mac no longer knows this phone.
                tokens.removeToken(for: server.id)
                sentToken = false
            }
            state = .pairing(server, attemptsLeft: nil)
        case .pairingUnavailable:
            let name = state.name ?? "The Mac"
            reset()
            alert = "\(name) isn’t accepting new devices right now. Try again in a few minutes."
        case .pairingFailed(let attemptsLeft):
            guard let server else { return }
            state = .pairing(server, attemptsLeft: attemptsLeft)
        case .paired(let token):
            guard let server else { return }
            tokens.save(token, for: server.id)
        case .welcome(let apps):
            guard let server else { return }
            installedApps = apps
            state = .connected(server)
        case .status(let status):
            self.status = status
            let running = Set(status.runningApps.map(\.processID))
            appIcons = appIcons.filter { running.contains($0.key) }
        case .appIcons(let icons):
            for icon in icons { appIcons[icon.processID] = icon.png }
        case .commandFailed(let message):
            alert = message
        }
    }

    private func end(_ connection: Connection, error: (any Error)?) {
        guard connection === self.connection else { return }
        let previous = state
        reset()
        switch previous {
        case .disconnected:
            break
        case .connecting(let name):
            alert = "Couldn’t connect to \(name). Check that Clickboard is running on the Mac and that both devices are on the same network."
        case .pairing(let server, let attemptsLeft):
            alert = attemptsLeft == 0
                ? "The code was wrong too many times. Connect to \(server.name) again to get a new code."
                : "\(server.name) stopped pairing."
        case .connected(let server):
            alert = error == nil
                ? "\(server.name) closed the connection."
                : "The connection to \(server.name) was lost."
        }
    }

    /// Lets go of the connection. Its tasks send what is queued, say goodbye and wait for the
    /// Mac to do the same. They are stopped after five seconds in case the Mac has gone.
    private func reset() {
        outbox?.finish()
        let finishing = tasks
        tasks = []
        if !finishing.isEmpty {
            Task {
                try? await Task.sleep(for: .seconds(5))
                finishing.forEach { $0.cancel() }
            }
        }
        connection = nil
        outbox = nil
        server = nil
        sentToken = false
        state = .disconnected
        status = ServerStatus()
        appIcons = [:]
        installedApps = []
    }
}
