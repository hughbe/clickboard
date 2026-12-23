import Communicate
import CommunicateUI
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
        /// Connecting or pairing. ``RemoteClient/pairing`` has a request while the Mac shows a code.
        case connecting(name: String)
        /// Trying to wake a Mac that sleeps, and to connect to it.
        case waking(TrustedDevice)
        /// Ready for commands.
        case connected(TrustedDevice)
        /// The connection dropped, and the client is connecting to the same Mac again. What the Mac
        /// last sent is still there, but commands aren't sent.
        case reconnecting(TrustedDevice)

        /// The name of the Mac, if there is one.
        public var name: String? {
            switch self {
            case .disconnected: nil
            case .connecting(let name): name
            case .waking(let mac), .connected(let mac), .reconnecting(let mac): mac.name
            }
        }

        /// The Mac that the phone is connected to, or connecting to again.
        public var mac: TrustedDevice? {
            switch self {
            case .disconnected, .connecting, .waking: nil
            case .connected(let mac), .reconnecting(let mac): mac
            }
        }
    }

    public private(set) var state = State.disconnected
    /// The Mac's volume and running apps.
    public private(set) var status = ServerStatus()
    /// What the Mac has told this phone about itself.
    public private(set) var macDetails: DeviceDetails?
    /// What to tell the Mac about this phone. Set this again when it changes.
    public var phoneDetails: DeviceDetails? {
        didSet {
            if let phoneDetails, phoneDetails != oldValue, isConnected { outbox?.enqueue(.device(details: phoneDetails)) }
        }
    }
    /// The icons of the Mac's running apps as PNG data, by process ID.
    public private(set) var appIcons: [Int32: Data] = [:]
    /// The apps the Mac can open.
    public private(set) var installedApps: [InstalledApp] = []
    /// The button whose steps the Mac is carrying out, if it has more than one.
    public private(set) var runningButton: CustomButton?
    /// A message for the user after a connection fails, drops or a command fails.
    public var alert: String?

    /// The files that the user sends from the Mac, or `nil` to ignore them.
    public let inbox: FileInbox?

    /// Asks the user for the code that a new Mac shows.
    public let pairing = PairingPrompt()
    /// The Macs that this phone has paired with.
    public let trustedMacs: TrustedDevices

    /// The communicator used to find Macs and connect to them.
    public let communicator: Communicator
    private let identity: @MainActor () throws -> DeviceIdentity
    private let reconnectionPolicy: ReconnectionPolicy
    /// Where to save the address of a Mac that was connected to by address.
    private let defaults: UserDefaults?
    /// Makes another connection to the Mac that the phone last connected to.
    private var dial: (@MainActor () -> Connection)?
    /// The address the phone is connecting to, unless it found the Mac with Bonjour.
    private var address: (host: String, port: UInt16)?

    private var connection: Connection?
    private var outbox: Outbox?
    /// The tasks that run the current connection. They keep it alive.
    private var tasks: [Task<Void, Never>] = []
    /// Gives up on a Mac that doesn't answer.
    private var timeout: Task<Void, Never>?
    /// Connects to the Mac again after a drop.
    private var reconnecting: Task<Void, Never>?
    /// Wakes a Mac and connects to it.
    private var waking: Task<Void, Never>?
    /// Whether to turn the Mac's display on once it lets this phone in.
    private var wakesDisplay = false
    /// Whether the user has just told the Mac to sleep, so that it is no surprise when it disconnects.
    private var expectsSleep = false
    private let wakeTime: Duration
    /// The clipboard commands that the Mac hasn't answered.
    private var clipboardRequests: [Int: CheckedContinuation<ClipboardReply, any Error>] = [:]
    private var lastClipboardRequest = 0
    /// The number of the latest command that runs a button's steps.
    private var lastRun = 0
    /// How many connections in a row dropped before the Mac let this phone in.
    private var dropsBeforeWelcome = 0

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - name: The name Macs show for this phone.
    ///   - identity: Returns the key that Macs recognize this phone by. It is called for each
    ///     connection, because the keychain can't be read while the phone is locked.
    ///   - trustedMacs: Where to remember the Macs this phone has paired with.
    ///   - reconnectionPolicy: How often to try to connect again after a connection drops.
    ///   - wakeTime: How long to try to wake a Mac.
    ///   - inbox: Receives files that the user sends from the Mac.
    ///   - defaults: Where to save the addresses of Macs, for ``MacTask`` and ``wake(_:)``. Pass `nil` not to
    ///     save them.
    public init(
        name: String,
        identity: @escaping @MainActor () throws -> DeviceIdentity = { try .stored(in: "Clickboard") },
        trustedMacs: TrustedDevices = TrustedDevices(),
        reconnectionPolicy: ReconnectionPolicy = ReconnectionPolicy(),
        wakeTime: Duration = .seconds(45),
        inbox: FileInbox? = nil,
        defaults: UserDefaults? = .standard
    ) {
        communicator = Communicator(
            serviceType: Clickboard.serviceType,
            name: name,
            maximumMessageSize: Clickboard.maximumMessageSize
        )
        self.identity = identity
        self.trustedMacs = trustedMacs
        self.reconnectionPolicy = reconnectionPolicy
        self.wakeTime = wakeTime
        self.inbox = inbox
        self.defaults = defaults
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
        start(name: name ?? host, address: (host, port)) { $0.connect(host: host, port: port) }
    }

    /// Queues a command. Does nothing until the Mac has accepted this phone, or while the client is
    /// connecting again. A click that arrived late could land on something else.
    public func send(_ command: RemoteCommand) {
        guard isConnected else { return }
        expectsSleep = command == .power(.sleep)
        outbox?.enqueue(command)
    }

    /// Does what a button is for. A button with several steps does nothing while the Mac is still
    /// carrying out the steps of another.
    public func press(_ button: CustomButton) {
        guard isConnected else { return }
        guard button.steps.count > 1 else {
            if let command = button.steps.first?.command { send(command) }
            return
        }
        guard runningButton == nil else { return }
        lastRun += 1
        runningButton = button
        send(.run(steps: button.steps, onlyIn: button.onlyIn, id: lastRun))
    }

    /// Stops the button that is running before its next step.
    public func stopRunningButton() {
        guard runningButton != nil else { return }
        runningButton = nil
        send(.stop(id: lastRun))
    }

    /// Puts an item on the Mac's clipboard, and returns when it is there.
    ///
    /// - Throws: ``ClipboardError`` with a message for the user, or `CancellationError`.
    public func sendToClipboard(_ item: ClipboardItem) async throws {
        let item = try await item.preparedForSending()
        _ = try await request { .setClipboard(item: item, id: $0) }
    }

    /// Gets the item on the Mac's clipboard. This can take a while, because macOS may ask the user on
    /// the Mac to allow it.
    ///
    /// - Throws: ``ClipboardError`` with a message for the user, or `CancellationError`.
    public func clipboardItem() async throws -> ClipboardItem {
        guard case .item(let item) = try await request({ .getClipboard(id: $0) }) else {
            throw ClipboardError("The Mac sent an answer that Clickboard doesn’t understand.")
        }
        return item
    }

    /// Sends a clipboard command and waits for the Mac's answer.
    private func request(_ command: (Int) -> RemoteCommand) async throws -> ClipboardReply {
        try Task.checkCancellation()
        guard isConnected, let outbox else { throw ClipboardError("Clickboard isn’t connected to the Mac.") }
        lastClipboardRequest += 1
        let id = lastClipboardRequest
        let reply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                clipboardRequests[id] = continuation
                outbox.enqueue(command(id))
            }
        } onCancel: {
            Task { @MainActor in
                clipboardRequests.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
        if case .failed(let message) = reply { throw ClipboardError(message) }
        return reply
    }

    /// Opens a second connection to the Mac for one task, such as sending files. The remote keeps
    /// working meanwhile, even while a large file is on its way.
    ///
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public func openTask() async throws -> MacTask {
        guard let mac = state.mac, let dial else { throw MacTaskError("Clickboard isn’t connected to a Mac.") }
        return try await MacTask.open(to: mac, trustedMacs: trustedMacs, dial: dial)
    }

    /// Opens another connection to the Mac to receive its screen as video. Call ``ScreenStream/show(_:)``
    /// on the result to start.
    ///
    /// - Throws: ``MacTaskError`` with a message for the user, or `CancellationError`.
    public func openScreen() async throws -> ScreenStream {
        guard let mac = state.mac, let dial else { throw MacTaskError("Clickboard isn’t connected to a Mac.") }
        return ScreenStream(try await MacTask.connect(to: mac, for: .screen, trustedMacs: trustedMacs, dial: dial))
    }

    /// Forgets the files that the Mac has sent, and stops receiving. Files that have been saved stay where
    /// they are.
    public func clearInbox() {
        for item in inbox?.items ?? [] where item.state == .waiting {
            // The Mac would otherwise offer it again.
            send(.fileSaved(file: item.id, failure: "The device didn’t want “\(item.file.name)”."))
        }
        inbox?.clear()
    }

    /// Sends the commands that are still queued, says goodbye to the Mac and forgets the
    /// connection. Also stops connecting again after a drop.
    public func disconnect() {
        reset()
    }

    /// Forgets a Mac, so the next connection to it asks for a pairing code. If the phone is connected to
    /// that Mac, this also disconnects.
    public func forget(_ mac: TrustedDevice) {
        if state.mac?.id == mac.id { disconnect() }
        trustedMacs.remove(mac)
        if let defaults { WakeDetails.save(nil, for: mac.identity, in: defaults) }
    }

    // MARK: Waking

    /// Whether the phone knows enough about a Mac to try to wake it. It learns this when it connects.
    public func canWake(_ mac: TrustedDevice) -> Bool { wakeDetails(for: mac) != nil }

    private func wakeDetails(for mac: TrustedDevice) -> WakeDetails? {
        defaults.flatMap { WakeDetails.saved(for: mac.identity, in: $0) }
    }

    /// Wakes a Mac that sleeps and connects to it. Also works if the Mac is awake already.
    ///
    /// A Mac wakes for a connection to an app that was listening when it went to sleep, or for a message
    /// to its network interface. This tries both, again and again, because waking takes a while.
    public func wake(_ mac: TrustedDevice) {
        guard let details = wakeDetails(for: mac), let communicator = prepareToConnect() else { return }
        state = .waking(mac)
        waking = Task {
            // The Mac may have another address now, or a device such as an Apple TV may answer for it.
            var peer: Peer?
            let searching = Task {
                for try await peers in communicator.browse() { peer = peers.first { $0.name == mac.name } }
            }
            defer { searching.cancel() }
            let deadline = ContinuousClock.now + wakeTime
            while ContinuousClock.now < deadline, !Task.isCancelled {
                await details.sendMagicPackets()
                var addresses: [(host: String, port: UInt16)?] = details.interfaces.map { ($0.host, details.port) }
                if peer != nil { addresses.append(nil) }
                for address in addresses {
                    let dial: @MainActor () -> Connection = { [peer] in
                        if let address { communicator.connect(host: address.host, port: address.port) } else { communicator.connect(to: peer!) }
                    }
                    do {
                        let connection = try await MacTask.connect(
                            to: mac, for: nil, trustedMacs: trustedMacs, within: .seconds(5), dial: dial
                        )
                        guard !Task.isCancelled else { return await connection.close() }
                        waking = nil
                        self.address = address
                        self.dial = dial
                        wakesDisplay = true
                        run(connection, pairedMac: mac)
                        return
                    } catch let error as MacTaskError where error.isFinal {
                        guard !Task.isCancelled else { return }
                        reset()
                        alert = error.localizedDescription
                        return
                    } catch {
                        // It isn't awake yet.
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            reset()
            alert = details.isAllowed == false
                ? "\(mac.name) isn’t set to wake for the network. When it’s awake, open System Settings on the Mac, search for “Wake for network access” and turn it on."
                : "Couldn’t wake \(mac.name). It may be shut down or on another network. Many laptops wake for the network only while they’re plugged in."
        }
    }

    // MARK: Connection

    private func start(
        name: String, address: (host: String, port: UInt16)? = nil, connect: @escaping (Communicator) -> Connection
    ) {
        guard let communicator = prepareToConnect() else { return }
        state = .connecting(name: name)
        self.address = address
        dial = { connect(communicator) }
        run(connect(communicator))
    }

    /// Ends the current connection, and returns a communicator with this phone's key. Returns `nil` and
    /// tells the user if the key can't be read.
    private func prepareToConnect() -> Communicator? {
        disconnect()
        alert = nil
        var communicator = communicator
        do {
            communicator.identity = try identity()
            return communicator
        } catch {
            alert = "Clickboard can’t connect without the key that identifies this device. \(error.localizedDescription)"
            return nil
        }
    }

    /// Pairs on a new connection if that is needed, then sends commands and receives until it ends.
    ///
    /// - Parameter pairedMac: The Mac, if this phone and the Mac have already recognized each other on
    ///   this connection. They do that once per connection.
    private func run(_ connection: Connection, pairedMac: TrustedDevice? = nil) {
        self.connection = connection
        let outbox = Outbox()
        self.outbox = outbox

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
                try await outbox.run { command in
                    try await connection.send(.clickboard(command))
                }
            } catch {
                self.end(connection, error: error)
            }
            // Everything that was queued has been sent, or can't be.
            await connection.close()
        }

        let receiving = Task {
            do {
                _ = try await connection.opened()
                self.stopTimeout(for: connection)
                let mac = if let pairedMac { pairedMac } else {
                    try await self.pairing.pair(connection, using: self.trustedMacs)
                }
                self.startTimeout(for: connection)
                try await connection.send(.clickboard(RemoteCommand.begin(purpose: .remote)))
                for try await message in connection.messages {
                    guard let decoded = try? message.decode(ServerMessage.self) else { continue }
                    self.receive(decoded, from: mac, on: connection)
                }
                self.end(connection, error: nil)
                await connection.finish(timeout: .seconds(3))
            } catch {
                self.end(connection, error: error)
            }
        }

        tasks = [watching, sending, receiving]
        startTimeout(for: connection)
    }

    /// Gives up if the Mac hasn't let this phone in after 15 seconds. The timeout doesn't run while
    /// the devices pair, because the user needs time to type the code.
    private func startTimeout(for connection: Connection) {
        guard connection === self.connection, !isConnected else { return }
        timeout?.cancel()
        timeout = Task {
            guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
            end(connection, error: ProtocolError.handshakeTimedOut)
        }
    }

    private func stopTimeout(for connection: Connection) {
        if connection === self.connection { timeout?.cancel() }
    }

    private func receive(_ message: ServerMessage, from mac: TrustedDevice, on connection: Connection) {
        guard connection === self.connection else { return }
        if case .welcome(let apps, let wake) = message {
            timeout?.cancel()
            dropsBeforeWelcome = 0
            installedApps = apps
            state = .connected(mac)
            if let wake, let defaults { WakeDetails.save(wake, for: mac.identity, in: defaults) }
            if let phoneDetails { outbox?.enqueue(.device(details: phoneDetails)) }
            if wakesDisplay {
                wakesDisplay = false
                send(.power(.wakeDisplay))
            }
            if let address { SavedAddress(mac: mac.identity, host: address.host, port: address.port).save(in: defaults) }
        }
        guard isConnected else { return }
        switch message {
        case .welcome:
            break
        case .status(let status):
            self.status = status
            let running = Set(status.runningApps.map(\.processID))
            appIcons = appIcons.filter { running.contains($0.key) }
        case .device(let details):
            macDetails = details
        case .appIcons(let icons):
            for icon in icons { appIcons[icon.processID] = icon.png }
        case .commandFailed(let message):
            alert = message
        case .finished(let id, let failure):
            // The user may have stopped it, and started another since.
            guard id == lastRun, runningButton != nil else { break }
            runningButton = nil
            if let failure { alert = failure }
        case .clipboard(let reply, let id):
            // There is no request if the user gave up waiting.
            clipboardRequests.removeValue(forKey: id)?.resume(returning: reply)
        case .fileOffered(let file):
            inbox?.add(file) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await openTask()
            }
        case .fileReceived, .screen, .screenFailed:
            // Files and the screen have connections of their own.
            break
        }
    }

    private func end(_ connection: Connection, error: (any Error)?) {
        guard connection === self.connection else { return }
        if let mac = state.mac, let error, Connection.isDrop(error), dropsBeforeWelcome < 3 {
            reconnect(connection, to: mac)
            return
        }
        let previous = state, sleeps = expectsSleep
        reset()
        switch previous {
        case .disconnected:
            break
        case .connecting(let name):
            alert = Self.message(for: error, connectingTo: name)
        case .waking(let mac):
            alert = Self.message(for: error, connectingTo: mac.name)
        case .connected where sleeps && error == nil:
            break
        case .connected(let mac), .reconnecting(let mac):
            alert = error == nil
                ? "\(mac.name) closed the connection."
                : "The connection to \(mac.name) was lost."
        }
    }

    /// Connects to the same Mac again. Commands that weren't sent before the drop are discarded.
    private func reconnect(_ dropped: Connection, to mac: TrustedDevice) {
        if let runningButton {
            alert = "The connection was lost while “\(runningButton.title)” was running, so the Mac may not have finished it."
        }
        letGoOfConnection()
        dropsBeforeWelcome += 1
        state = .reconnecting(mac)
        reconnecting = Task {
            do {
                let connection = try await dropped.reconnect(using: trustedMacs, policy: reconnectionPolicy)
                guard !Task.isCancelled else { return }
                run(connection, pairedMac: mac)
            } catch {
                // `disconnect` cancels this task.
                guard !Task.isCancelled else { return }
                reset()
                alert = switch error as? ReconnectionError {
                case .pairingNeeded:
                    "\(mac.name) no longer recognizes this device. Connect to it again to pair."
                case .differentDevice:
                    "The connection to \(mac.name) was lost, and a different device answered at its address."
                case .notPossible, .keepsDropping, nil:
                    "The connection to \(mac.name) was lost. Check that Clickboard is running on the Mac and that both devices are on the same network."
                }
            }
        }
    }

    /// What to tell the user when a connection fails before the Mac lets the phone in. Returns `nil`
    /// if the user gave up.
    private static func message(for error: (any Error)?, connectingTo name: String) -> String? {
        if error is CancellationError { return nil }
        if case .unsupportedVersion = error as? ProtocolError {
            return "\(name) runs a different version of Clickboard. Update Clickboard on both devices."
        }
        return switch error as? PairingError {
        case .declined:
            "\(name) didn’t allow this device to connect."
        case .unavailable:
            "\(name) isn’t accepting new devices right now. Try again in a few minutes."
        case .expired:
            "The code wasn’t entered in time. Connect to \(name) again to get a new code."
        case .tooManyWrongCodes:
            "The code was wrong too many times. Connect to \(name) again to get a new code."
        case .unverified, .notPaired:
            "\(name) couldn’t prove that it showed the code, so it may not be your Mac. Clickboard disconnected from it."
        case .stopped:
            "\(name) stopped pairing."
        case .notTrusted:
            "\(name) no longer recognizes this device. Connect to it again to pair."
        case nil:
            "Couldn’t connect to \(name). Check that Clickboard is running on the Mac and that both devices are on the same network."
        }
    }

    /// Lets go of the connection and what the Mac sent.
    private func reset() {
        reconnecting?.cancel()
        reconnecting = nil
        waking?.cancel()
        waking = nil
        wakesDisplay = false
        expectsSleep = false
        dropsBeforeWelcome = 0
        letGoOfConnection()
        state = .disconnected
        status = ServerStatus()
        macDetails = nil
        appIcons = [:]
        installedApps = []
    }

    /// Lets go of the connection. Its tasks send what is queued, say goodbye and wait for the
    /// Mac to do the same. They are stopped after five seconds in case the Mac has gone.
    private func letGoOfConnection() {
        timeout?.cancel()
        pairing.cancel()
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
        runningButton = nil
        let unanswered = clipboardRequests.values
        clipboardRequests = [:]
        for request in unanswered {
            request.resume(throwing: ClipboardError("The connection was lost before the Mac answered."))
        }
    }
}
