import AVFoundation
import ClickboardKit
import SwiftUI

/// Shows the Mac's screen live. A tap clicks what is under the finger, and the whole view is also a trackpad,
/// so the Mac can be used from across the room.
struct ScreenView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.clicksWhereTapped) private var clicksWhereTapped = true
    @State private var player = ScreenPlayer()
    @State private var taps = TapLocator()
    /// What an enlarged picture is centered on after a tap, or `nil` to follow the pointer. The picture would
    /// otherwise move under the user's finger with each tap.
    @State private var heldCenter: CGPoint?
    @State private var zoom = 1.0
    @State private var isDragging = false
    @State private var isTyping = false
    /// Counts how often the user tried again.
    @State private var attempt = 0

    private struct Session: Hashable {
        var isActive: Bool
        var attempt: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            picture
        }
        .background(.black)
        .preferredColorScheme(.dark)
        .keepsScreenOn()
        .sendsAttachedKeyboard()
        .task(id: Session(isActive: client.isConnected && scenePhase != .background, attempt: attempt)) {
            guard client.isConnected, scenePhase != .background else { return }
            await player.run(with: client)
        }
    }

    private var picture: some View {
        GeometryReader { proxy in
            let frame = ScreenLayout.frame(for: player.size ?? .zero, in: proxy.size, zoom: zoom, pointer: heldCenter ?? player.pointer)
            ZStack(alignment: .topLeading) {
                VideoLayer(view: player.view)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .opacity(player.size == nil ? 0 : 1)
                    .accessibilityHidden(true)
                Trackpad(isDragging: $isDragging) { factor in
                    zoom = min(max(zoom * factor, ScreenLayout.zoomRange.lowerBound), ScreenLayout.zoomRange.upperBound)
                } pointerCommand: { location, isDragging in
                    pointerCommand(at: location, in: frame, isDragging: isDragging)
                } onPointerMove: {
                    if heldCenter != nil { withAnimation { heldCenter = nil } }
                }
                .disabled(!client.isConnected)
            }
        }
        .clipped()
        .overlay { message }
        .overlay(alignment: .top) { ConnectionBanner().padding(.top, 8) }
    }

    /// Puts the Mac's pointer on the point of the picture under a finger. Beside the picture, the view stays a
    /// trackpad.
    private func pointerCommand(at location: CGPoint, in frame: CGRect, isDragging: Bool) -> RemoteCommand? {
        guard clicksWhereTapped, player.size != nil, let display = player.displayID else { return nil }
        let point = isDragging
            ? ScreenLayout.nearestPoint(to: location, in: frame)
            : taps.point(at: location, in: frame, time: ProcessInfo.processInfo.systemUptime)
        guard let point else { return nil }
        if heldCenter == nil { heldCenter = player.pointer ?? CGPoint(x: 0.5, y: 0.5) }
        return .moveTo(display: display, x: point.x, y: point.y)
    }

    @ViewBuilder
    private var message: some View {
        if let failure = player.failure, client.isConnected {
            ContentUnavailableView {
                Label("Can’t Show the Screen", systemImage: "display.trianglebadge.exclamationmark")
            } description: {
                Text(failure)
            } actions: {
                Button("Try Again") { attempt += 1 }
                    .buttonStyle(.glass)
            }
            .background(.black)
        } else if player.isWaiting, client.isConnected {
            ProgressView("Waiting for the Mac’s screen…")
                .allowsHitTesting(false)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("Close", systemImage: "xmark") { dismiss() }
            Spacer()
            if zoom > 1 {
                Button("Zoom Out", systemImage: "arrow.down.right.and.arrow.up.left") {
                    withAnimation {
                        zoom = 1
                        heldCenter = nil
                    }
                }
            }
            Button("Mac’s Sound", systemImage: player.playsSound ? "speaker.wave.2.fill" : "speaker.slash.fill") {
                player.playsSound.toggle()
            }
            .tint(player.playsSound ? .accentColor : nil)
            .accessibilityValue(player.playsSound ? "On" : "Off")
            if player.displays.count > 1 {
                Menu("Display", systemImage: "display.2") {
                    Picker("Display", selection: Binding(get: { player.displayID }, set: {
                        player.show($0)
                        heldCenter = nil
                    })) {
                        ForEach(player.displays) { display in
                            Text(display.name).tag(Optional(display.id))
                        }
                    }
                }
            }
            KeyInputField(isFocused: $isTyping) { client.type($0) }
            .frame(width: 44, height: 44)
            .overlay {
                Image(systemName: isTyping ? "keyboard.chevron.compact.down" : "keyboard")
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .glassEffect(.regular.tint(isTyping ? .accentColor.opacity(0.35) : nil).interactive(), in: .circle)
            .disabled(!client.isConnected)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// Receives the Mac's screen and draws it.
@Observable
@MainActor
final class ScreenPlayer {
    @ObservationIgnored let view = VideoLayer.LayerView()
    /// The size of the picture in pixels, once there is one.
    private(set) var size: CGSize?
    /// Where the pointer is on the picture, from 0 to 1 in each direction. If it moves to another
    /// display, this stays where it was last.
    private(set) var pointer: CGPoint?
    /// Why the connection for the video couldn't be opened.
    private var connectionFailure: String?
    private var stream: ScreenStream?
    /// The display that the user chose.
    private var chosenDisplay: UInt32?

    /// Whether to play what the Mac plays. This starts off, so that the phone doesn't make a sound that
    /// the user didn't ask for.
    var playsSound = false {
        didSet {
            guard playsSound != oldValue else { return }
            if !playsSound { stopSound() }
            stream?.show(stream?.displayID, withSound: playsSound)
        }
    }

    /// Plays the sound. This exists only while there is some, because creating it opens the speaker, which
    /// could disturb another app's sound.
    @ObservationIgnored private var sound: SoundPlayer?
    @ObservationIgnored private var unpacker = VideoUnpacker()
    @ObservationIgnored private var needsKeyframe = true
    @ObservationIgnored private var lastRestart = ContinuousClock.now - .seconds(10)

    var displays: [MacDisplay] { stream?.displays ?? [] }
    var displayID: UInt32? { stream?.displayID }

    /// Why there is no picture. The message is written for the user.
    var failure: String? {
        switch stream?.state {
        case .failed(let message): message
        case .ended: "The connection for the Mac’s screen was lost."
        case .starting, .showing, nil: connectionFailure
        }
    }

    var isWaiting: Bool { failure == nil && stream?.state != .showing }

    /// Shows the screen until the task is cancelled.
    func run(with client: RemoteClient) async {
        connectionFailure = nil
        do {
            let stream = try await client.openScreen()
            defer {
                stream.close()
                stopSound()
                // Keep the last picture on screen while the phone connects again.
                self.stream = nil
            }
            unpacker = VideoUnpacker()
            needsKeyframe = true
            stream.onPacket = { [weak self, weak stream] packet in
                guard let self, let stream else { return }
                draw(packet, from: stream)
                stream.shown(packet)
            }
            stream.onSound = { [weak self] packet in
                // Some can still arrive after the user turned the sound off.
                guard let self, playsSound else { return }
                let player = sound ?? SoundPlayer()
                sound = player
                player.play(packet)
            }
            self.stream = stream
            stream.show(chosenDisplay, withSound: playsSound)
            while !Task.isCancelled { try await Task.sleep(for: .seconds(60)) }
        } catch {
            if !Task.isCancelled { connectionFailure = error.localizedDescription }
        }
    }

    func show(_ display: UInt32?) {
        chosenDisplay = display
        pointer = nil
        stream?.show(display, withSound: playsSound)
    }

    private func stopSound() {
        sound?.finish()
        sound = nil
    }

    private func draw(_ packet: VideoPacket, from stream: ScreenStream) {
        let renderer = view.displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            needsKeyframe = true
        }
        if needsKeyframe, !packet.isKeyframe {
            // Ask for a keyframe, but not again and again if that doesn't help.
            guard ContinuousClock.now - lastRestart > .seconds(2) else { return }
            lastRestart = .now
            stream.show(stream.displayID, withSound: playsSound)
            return
        }
        guard let sample = unpacker.sampleBuffer(for: packet) else { return }
        needsKeyframe = false
        renderer.enqueue(sample)
        if packet.isKeyframe { size = unpacker.size }
        if let pointer = packet.pointer { self.pointer = pointer }
    }
}

/// A view that shows video frames as soon as they arrive.
struct VideoLayer: UIViewRepresentable {
    let view: LayerView

    func makeUIView(context: Context) -> LayerView { view }
    func updateUIView(_ view: LayerView, context: Context) {}

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    }
}
