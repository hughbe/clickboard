import Communicate
import Foundation
import Observation

/// Receives the Mac's screen as video, on a connection of its own. A large frame then doesn't hold up
/// the pointer.
///
/// Set ``onPacket``, call ``show(_:)``, and call ``shown(_:)`` for each packet. The Mac leaves out
/// frames while the phone is behind, so the picture is late by a few frames at most.
@Observable
@MainActor
public final class ScreenStream {
    public enum State: Sendable, Hashable {
        /// Waiting for the first frame.
        case starting
        case showing
        /// There won't be more frames unless ``ScreenStream/show(_:)`` works. The message is written for
        /// the user.
        case failed(message: String)
        /// The connection has ended.
        case ended
    }

    public private(set) var state = State.starting
    /// The Mac's displays.
    public private(set) var displays: [MacDisplay] = []
    /// Which display the Mac is sending.
    public private(set) var displayID: UInt32?
    /// Called with each frame, in order.
    @ObservationIgnored public var onPacket: ((VideoPacket) -> Void)?
    /// Called with each piece of sound, in order.
    @ObservationIgnored public var onSound: ((SoundPacket) -> Void)?

    private let connection: Connection
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var sender: Task<Void, Never>?
    @ObservationIgnored private let outbox = Outbox()

    init(_ connection: Connection) {
        self.connection = connection
        sender = Task { [outbox] in
            try? await outbox.run { try await connection.send(.clickboard($0)) }
            await connection.close()
        }
        reader = Task { [weak self] in
            do {
                while let message = try await connection.receive() {
                    guard let self else { return }
                    receive(message)
                }
            } catch {}
            self?.state = .ended
            await connection.finish(timeout: .seconds(1))
        }
    }

    isolated deinit {
        reader?.cancel()
        sender?.cancel()
    }

    private func receive(_ message: Message) {
        if message.contentType == .audio {
            guard let packet = SoundPacket(message.content) else { return }
            outbox.enqueue(.soundReceived(packet: packet.number))
            onSound?(packet)
            return
        }
        if message.contentType == .data {
            guard let packet = VideoPacket(message.content) else { return }
            state = .showing
            onPacket?(packet)
            return
        }
        switch try? message.decode(ServerMessage.self) {
        case .screen(let displays, let showing):
            self.displays = displays
            displayID = showing
        case .screenFailed(let message):
            state = .failed(message: message)
        default:
            break
        }
    }

    /// Asks for a display, or the main one if `display` is `nil`. The next frame is a keyframe, so this
    /// also starts the picture again after the phone couldn't decode it.
    public func show(_ display: UInt32? = nil, withSound: Bool = false) {
        guard state != .ended else { return }
        // Keep the picture if only the sound changes.
        if state != .showing || display != displayID { state = .starting }
        outbox.enqueue(.showScreen(display: display, withSound: withSound))
    }

    /// Tells the Mac that the phone is ready for another frame.
    public func shown(_ packet: VideoPacket) {
        outbox.enqueue(.screenShown(frame: packet.number))
    }

    /// Stops the video and says goodbye to the Mac.
    public func close() {
        onPacket = nil
        onSound = nil
        outbox.finish()
    }
}
