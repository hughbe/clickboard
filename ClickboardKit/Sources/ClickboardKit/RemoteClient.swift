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
        /// Connecting, or connected and waiting for the Mac to recognize this phone.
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
    private let identity: @MainActor () throws -> DeviceIdentity
    private let trustedMacs: TrustedMacs

    private var connection: Connection?
    private var server: ServerInfo?
    /// Whether the Mac at the other end is one this phone paired with.
    private var isTrusted = false
    /// The check of the code that the user typed last, until the Mac has answered.
    private var exchange: CodeExchange?
    private var proof: CodeExchange.Proof?
    private var codesTried = 0
    private var outbox: Outbox?
    /// The tasks that run the current connection. They keep it alive.
    private var tasks: [Task<Void, Never>] = []

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - name: The name Macs show for this phone.
    ///   - identity: Returns the key that Macs recognize this phone by. It is called for each
    ///     connection, because the keychain can't be read while the phone is locked.
    ///   - trustedMacs: Where to remember the Macs this phone has paired with.
    public init(
        name: String,
        identity: @escaping @MainActor () throws -> DeviceIdentity = { try .stored(in: "Clickboard") },
        trustedMacs: TrustedMacs = TrustedMacs()
    ) {
        communicator = Communicator(
            serviceType: Clickboard.serviceType,
            name: name,
            maximumMessageSize: Clickboard.maximumMessageSize
        )
        self.identity = identity
        self.trustedMacs = trustedMacs
    }

    public var isConnected: Bool {
        if case .connected = state { true } else { false }
    }

    /// Connects to a Mac found with Bonjour, replacing any current connection.
    public func connect(to peer: Peer) {
        start(name: peer.name) { $0.connect(to: peer) }
    }

    /// Connects to a Mac by its address, replacing any current connection.
    public func connect(host: String, port: UInt16, name: String? = nil) {
        start(name: name ?? host) { $0.connect(host: host, port: port) }
    }

    /// Checks the pairing code that the user read from the Mac. The code itself isn't sent. Does
    /// nothing while the Mac is still checking the last one.
    public func pair(code: String) {
        guard case .pairing = state, let connection, exchange == nil, codesTried < Clickboard.pairingAttempts else { return }
        codesTried += 1
        Task {
            do {
                let exchange = try await connection.codeExchange(code: code, role: .typesCode)
                guard connection === self.connection else { return }
                self.exchange = exchange
                outbox?.enqueue(.pairingShare(value: exchange.share))
            } catch {
                end(connection, error: error)
            }
        }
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

    /// Forgets a Mac, so the next connection asks for a pairing code.
    public func forgetPairing(with server: ServerInfo) {
        trustedMacs.remove(server.identity)
    }

    // MARK: Connection

    private func start(name: String, connect: (Communicator) -> Connection) {
        disconnect()
        var communicator = communicator
        do {
            communicator.identity = try identity()
        } catch {
            alert = "Clickboard can’t connect without the key that identifies this iPhone. \(error.localizedDescription)"
            return
        }
        let connection = connect(communicator)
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
                self.opened(connection, to: try await connection.opened())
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
            // Give up on a Mac that doesn't answer.
            try? await Task.sleep(for: .seconds(15))
            if connection === self.connection, case .connecting = self.state {
                self.end(connection, error: CancellationError())
            }
        }
    }

    /// Asks a Mac that this phone paired with to let it in, and any other Mac to show a code.
    private func opened(_ connection: Connection, to mac: Connection.RemoteDevice) {
        guard connection === self.connection else { return }
        server = ServerInfo(identity: mac.identity, name: String(mac.name.prefix(64)))
        isTrusted = trustedMacs.contains(mac.identity)
        outbox?.enqueue(isTrusted ? .resume : .requestPairing)
    }

    private func receive(_ message: ServerMessage, on connection: Connection) {
        guard connection === self.connection, let server else { return }
        switch message {
        case .pairingRequired:
            guard !isConnected else { return }
            if isTrusted {
                // The Mac no longer knows this phone.
                trustedMacs.remove(server.identity)
                isTrusted = false
            }
            state = .pairing(server, attemptsLeft: nil)
        case .pairingShare(let share):
            guard let exchange, proof == nil else { return }
            do {
                let proof = try exchange.proof(for: share)
                self.proof = proof
                outbox?.enqueue(.pairingProof(value: proof.value))
            } catch {
                end(connection, error: error)
            }
        case .pairingUnavailable:
            let name = state.name ?? "The Mac"
            reset()
            alert = "\(name) isn’t accepting new devices right now. Try again in a few minutes."
        case .pairingFailed(let attemptsLeft):
            guard case .pairing = state, exchange != nil else { return }
            exchange = nil
            proof = nil
            // A device that pretends to be the Mac gets one guess at the code for each code the
            // user types, so don't let it ask for more of them than a Mac would.
            let left = min(attemptsLeft, Clickboard.pairingAttempts - codesTried)
            state = .pairing(server, attemptsLeft: max(0, left))
            if left <= 0 { end(connection, error: nil) }
        case .paired(let macProof):
            guard let proof else { return }
            guard proof.matches(macProof) else {
                reset()
                alert = "\(server.name) couldn’t prove that it showed the code, so it may not be your Mac. Clickboard disconnected from it."
                return
            }
            trustedMacs.add(server.identity)
            isTrusted = true
        case .welcome(let apps):
            // Anyone can claim to be a Mac. Send commands, which include what the user types, only
            // to one that proved it.
            guard isTrusted else { return }
            installedApps = apps
            state = .connected(server)
        case .status(let status):
            guard isConnected else { return }
            self.status = status
            let running = Set(status.runningApps.map(\.processID))
            appIcons = appIcons.filter { running.contains($0.key) }
        case .appIcons(let icons):
            guard isConnected else { return }
            for icon in icons { appIcons[icon.processID] = icon.png }
        case .commandFailed(let message):
            guard isConnected else { return }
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
            if case .unsupportedVersion = error as? ProtocolError {
                alert = "\(name) runs a different version of Clickboard. Update Clickboard on both devices."
                return
            }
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
        isTrusted = false
        exchange = nil
        proof = nil
        codesTried = 0
        state = .disconnected
        status = ServerStatus()
        appIcons = [:]
        installedApps = []
    }
}
