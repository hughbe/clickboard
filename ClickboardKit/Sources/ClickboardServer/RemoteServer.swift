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
    /// The computer's model, system, battery and free space.
    func deviceDetails() -> DeviceDetails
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
    /// Starts capturing a display, or the main one if `display` is `nil` or no longer connected, and what
    /// the computer plays if `withSound` is `true`.
    ///
    /// - Throws: An error whose description is shown to the user on the phone.
    func captureScreen(_ display: UInt32?, withSound: Bool) async throws -> ScreenCapture
    /// How to wake the computer when it sleeps, or `nil` if it can't be woken.
    ///
    /// - Parameter port: The port that the server listens on.
    func wakeDetails(port: UInt16) async -> WakeDetails?
    /// The folder to save files from phones in.
    var filesFolder: URL { get }
    /// A stream that yields whenever ``status()`` or ``deviceDetails()`` may have changed.
    func statusChanges() -> AsyncStream<Void>
}

/// An error a ``HostController`` throws, with a message for the user.
public struct HostError: LocalizedError, Sendable {
    public var errorDescription: String?

    public init(_ message: String) {
        errorDescription = message
    }
}

/// The app in front has no window to move.
struct NoWindowError: LocalizedError {
    var errorDescription: String? { "The app in front on the Mac has no window to move." }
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
        /// What the phone has told this Mac about itself.
        public var details: DeviceDetails?
    }

    /// The name that phones show for this Mac.
    public let name: String
    /// Lets in the phones that have paired, and has the codes to show for new ones.
    public let pairing: PairingHost
    public private(set) var listenerState: Communicator.HostingState?
    /// The paired phones that are connected now.
    public private(set) var clients: [Client] = []
    /// The paired phones that are showing this Mac's screen now.
    public private(set) var screenViewers: [ScreenViewer] = []

    /// A phone that shows this computer's screen.
    public struct ScreenViewer: Identifiable, Sendable {
        /// The connection for the video, which isn't the remote's.
        public let id: Connection.ID
        public let name: String
        let deviceID: TrustedDevice.ID
        /// Whether the phone also gets what this computer plays.
        public fileprivate(set) var hasSound: Bool
    }

    /// A file that the user sends to a phone.
    public struct OutgoingFile: Identifiable, Sendable, Hashable {
        public enum State: Sendable, Hashable {
            /// The phone hasn't asked for it yet.
            case waiting
            /// How much has been sent, from 0 to 1.
            case sending(Double)
            case sent
            /// The message is written for the user.
            case failed(String)
        }

        public let offer: OfferedFile
        public let phoneName: String
        public fileprivate(set) var state = State.waiting
        fileprivate let url: URL
        fileprivate let deviceID: TrustedDevice.ID
        public var id: UUID { offer.id }

        /// Whether nothing more will happen to it.
        public var isDone: Bool {
            switch state {
            case .waiting, .sending: false
            case .sent, .failed: true
            }
        }
    }

    /// The files that the user has sent, oldest first, until ``clearFiles()`` removes them.
    public private(set) var outgoingFiles: [OutgoingFile] = []

    private let identity: DeviceIdentity
    private let host: any HostController
    private let port: UInt16?
    private let advertise: Bool
    private var listener: Task<Void, Never>?
    /// Counts calls to start and stop, so that a listener that was stopped can't change the
    /// state of one that started after it.
    private var listenerRun = 0
    /// The open connections and the tasks serving them, for closing one early.
    private var sessions: [Connection.ID: Session] = [:]

    private struct Session {
        var connection: Connection
        var task: Task<Void, any Error>
        /// The phone, once the Mac has let it in.
        var deviceID: TrustedDevice.ID?
    }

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

    /// How long a phone can take to show a frame of the Mac's screen before the Mac stops sending it.
    var screenPatience = Duration.seconds(5)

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

    /// Forgets a paired phone and closes its connections.
    public func forget(_ device: TrustedDevice) {
        pairing.trustedDevices.remove(device)
        outgoingFiles.removeAll { $0.deviceID == device.id }
        for session in sessions.values where session.deviceID == device.id {
            session.task.cancel()
        }
    }

    // MARK: Sending files

    /// Sends files to a phone that is connected. ``outgoingFiles`` shows what becomes of them.
    public func send(_ files: [URL], to client: Client) {
        var offers: [OfferedFile] = []
        for url in files {
            do {
                let source = try FileSource(url)
                let file = OutgoingFile(
                    offer: OfferedFile(name: source.name, size: source.size), phoneName: client.name, url: url, deviceID: client.deviceID
                )
                outgoingFiles.append(file)
                offers.append(file.offer)
            } catch {
                outgoingFiles.append(OutgoingFile(
                    offer: OfferedFile(name: url.lastPathComponent, size: 0), phoneName: client.name,
                    state: .failed(error.localizedDescription), url: url, deviceID: client.deviceID
                ))
            }
        }
        offer(offers, on: client.id)
    }

    /// Removes all files from ``outgoingFiles``, and stops sending them.
    public func clearFiles() {
        outgoingFiles = []
    }

    private func offer(_ files: [OfferedFile], on connection: Connection.ID) {
        guard let connection = sessions[connection]?.connection else { return }
        Task {
            // If this fails, the phone gets the offers when it connects again.
            for file in files { try? await connection.send(.clickboard(ServerMessage.fileOffered(file))) }
        }
    }

    private func setState(_ state: OutgoingFile.State, for file: UUID) {
        guard let index = outgoingFiles.firstIndex(where: { $0.id == file }) else { return }
        outgoingFiles[index].state = state
    }

    /// Sends a file that the phone has asked for.
    ///
    /// - Parameter isWanted: Whether the phone is still there.
    private func deliver(
        _ file: UUID, id: Int, to device: TrustedDevice, on connection: Connection, while isWanted: () -> Bool
    ) async {
        // Another phone must not get it.
        guard let outgoing = outgoingFiles.first(where: { $0.id == file && $0.deviceID == device.id }) else {
            let failure = "The Mac no longer sends this file."
            try? await connection.send(.clickboard(ServerMessage.finished(id: id, failure: failure)))
            return
        }
        var failure: String?
        do {
            let source = try FileSource(outgoing.url)
            guard source.size == outgoing.offer.size else { throw HostError("“\(source.name)” has changed. Send it again.") }
            setState(.sending(0), for: file)
            while let piece = try await source.next() {
                guard isWanted() else { throw HostError("\(device.name) stopped receiving “\(source.name)”.") }
                guard outgoingFiles.contains(where: { $0.id == file }) else { throw HostError("The Mac stopped sending “\(source.name)”.") }
                try await connection.send(.data(piece))
                setState(.sending(await source.progress), for: file)
            }
        } catch {
            failure = error is HostError || error is MacTaskError
                ? error.localizedDescription : "The connection to \(device.name) was lost."
            setState(.failed(failure!), for: file)
        }
        try? await connection.send(.clickboard(ServerMessage.finished(id: id, failure: failure)))
    }

    /// Notes what the phone did with a file.
    private func phoneSaved(_ file: UUID, failure: String?, on device: TrustedDevice) {
        guard let current = outgoingFiles.first(where: { $0.id == file && $0.deviceID == device.id }), !current.isDone else { return }
        setState(failure.map { .failed($0) } ?? .sent, for: file)
    }

    // MARK: Connections

    /// Serves a connection in a task of its own, so that ``forget(_:)`` can end it without
    /// stopping the listener.
    private func runSession(on connection: Connection) async throws {
        let session = Task { try await self.serve(connection) }
        sessions[connection.id] = Session(connection: connection, task: session)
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
        sessions[connection.id]?.deviceID = device.id
        guard let first = try await connection.receive(),
              case .begin(let purpose) = try? first.decode(RemoteCommand.self)
        else { return }
        switch purpose {
        case .remote: try await serveRemote(connection, for: device)
        case .task: try await serveTask(connection, for: device)
        case .screen: try await serveScreen(connection, for: device)
        }
    }

    /// Sends the Mac's status and carries out commands until the phone disconnects.
    private func serveRemote(_ connection: Connection, for device: TrustedDevice) async throws {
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
        offer(outgoingFiles.filter { $0.deviceID == device.id && $0.state == .waiting }.map(\.offer), on: connection.id)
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
            case .device(let details):
                if let index = clients.firstIndex(where: { $0.id == connection.id }) { clients[index].details = details }
            case .run(let steps, let app, let id):
                await start(steps, onlyIn: app, id: id, for: connection)
            case .stop(let id):
                stopRun(for: connection.id, id: id)
            case .openLink(let url, let id):
                Task { await open(url, id: id, for: connection) }
            case .fileSaved(let file, let failure):
                phoneSaved(file, failure: failure, on: device)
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

    /// Runs a button, opens links, or receives or sends files. Sends nothing that the phone didn't ask for.
    private func serveTask(_ connection: Connection, for device: TrustedDevice) async throws {
        var file: (receiver: FileReceiver, id: Int)?
        /// The files that the phone has asked for and hasn't saved.
        var delivering: Set<UUID> = []
        var isOpen = true
        defer {
            isOpen = false
            for file in delivering { phoneSaved(file, failure: "\(device.name) disconnected before it had the whole file.", on: device) }
            stopRun(for: connection.id)
            // The phone left before the whole file had arrived.
            if let receiver = file?.receiver { Task { await receiver.discard() } }
        }
        /// Saves the file if it is complete, and tells the phone.
        func finish(_ receiver: FileReceiver, id: Int) async throws {
            guard await receiver.isComplete else { return }
            file = nil
            try await receiver.save(in: host.filesFolder)
            try await connection.send(.clickboard(ServerMessage.fileReceived(id: id, failure: nil)))
        }
        /// Gives up on a file. The rest of its bytes are ignored.
        func fail(_ id: Int, _ error: any Error) async throws {
            if let receiver = file?.receiver { await receiver.discard() }
            file = nil
            try await connection.send(.clickboard(ServerMessage.fileReceived(id: id, failure: error.localizedDescription)))
        }

        for try await message in connection.messages {
            if message.contentType == .data {
                guard let (receiver, id) = file else { continue }
                do {
                    try await receiver.append(message.content)
                    try await finish(receiver, id: id)
                } catch {
                    try await fail(id, error)
                }
                continue
            }
            switch try? message.decode(RemoteCommand.self) {
            case .run(let steps, let app, let id):
                await start(steps, onlyIn: app, id: id, for: connection)
            case .stop(let id):
                stopRun(for: connection.id, id: id)
            case .openLink(let url, let id):
                await open(url, id: id, for: connection)
            case .getFile(let file, let id):
                delivering.insert(file)
                // This keeps reading meanwhile, to notice when the phone says goodbye.
                Task { await deliver(file, id: id, to: device, on: connection) { isOpen } }
            case .fileSaved(let file, let failure):
                delivering.remove(file)
                phoneSaved(file, failure: failure, on: device)
            case .startFile(let name, let size, let id):
                if let receiver = file?.receiver { await receiver.discard() }
                file = nil
                do {
                    let receiver = try FileReceiver(name: name, size: size, on: .mac)
                    file = (receiver, id)
                    try await finish(receiver, id: id)
                } catch {
                    try await fail(id, error)
                }
            default:
                continue
            }
        }
    }

    /// Sends video of the screen until the phone disconnects.
    private func serveScreen(_ connection: Connection, for device: TrustedDevice) async throws {
        // The phone may have connected again before this Mac noticed that it had gone.
        for viewer in screenViewers where viewer.deviceID == device.id {
            sessions[viewer.id]?.task.cancel()
        }
        let sender = ScreenSender(patience: screenPatience) { try await connection.send($0) }
        defer {
            sender.stop()
            screenViewers.removeAll { $0.id == connection.id }
        }
        for try await message in connection.messages {
            switch try? message.decode(RemoteCommand.self) {
            case .showScreen(let display, let withSound):
                if let index = screenViewers.firstIndex(where: { $0.id == connection.id }) {
                    screenViewers[index].hasSound = withSound
                } else {
                    screenViewers.append(ScreenViewer(id: connection.id, name: device.name, deviceID: device.id, hasSound: withSound))
                }
                sender.start { [host] in try await host.captureScreen(display, withSound: withSound) } onEnd: {
                    self.screenViewers.removeAll { $0.id == connection.id }
                }
            case .screenShown(let frame):
                sender.phoneShowed(frame)
            case .soundReceived(let packet):
                sender.phoneReceivedSound(packet)
            default:
                continue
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

    /// Opens a web link, and tells the phone when that is done.
    ///
    /// Other links could open a file on this Mac or make an app do something, so they are refused.
    private func open(_ url: URL, id: Int, for connection: Connection) async {
        var failure: String?
        do {
            guard ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else {
                throw HostError("Clickboard can open only web links on the Mac.")
            }
            try await host.perform(.openLink(url: url, id: id))
        } catch {
            failure = error.localizedDescription
        }
        try? await connection.send(.clickboard(ServerMessage.finished(id: id, failure: failure)))
    }

    /// Starts carrying out the steps of a button, and tells the phone when they are done.
    private func start(_ steps: [CustomButton.Step], onlyIn app: InstalledApp?, id: Int, for connection: Connection) async {
        guard run == nil else {
            let failure = "The Mac is still carrying out the steps of another button. Try again when it has finished."
            try? await connection.send(.clickboard(ServerMessage.finished(id: id, failure: failure)))
            return
        }
        let task = Task {
            var failure: String?
            do {
                try await StepRunner(host: host).run(steps, onlyIn: app)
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
        let apps = await host.installedApps()
        let wake: WakeDetails? = if let port = listeningPort { await host.wakeDetails(port: port) } else { nil }
        try await connection.send(.clickboard(ServerMessage.welcome(installedApps: apps, wake: wake)))
        let changes = host.statusChanges()
        return Task {
            var last = self.host.status()
            var lastDetails = self.host.deviceDetails()
            var sentIcons = Set(last.runningApps.map(\.processID))
            do {
                try await connection.send(.clickboard(ServerMessage.device(details: lastDetails)))
                try await self.send(last, withIconsFor: sentIcons, on: connection)
                for await _ in changes {
                    let details = self.host.deviceDetails()
                    if details != lastDetails {
                        lastDetails = details
                        try await connection.send(.clickboard(ServerMessage.device(details: details)))
                    }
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
