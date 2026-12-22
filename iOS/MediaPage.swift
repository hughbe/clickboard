import ClickboardKit
import SwiftUI

/// Controls whatever is playing on the Mac, and its volume.
struct MediaPage: View {
    @Environment(RemoteClient.self) private var client
    /// The slider's position while the user drags it, so that status updates from the Mac
    /// don't move it under their finger.
    @State private var draggedVolume: Double?
    @State private var isDraggingVolume = false

    var body: some View {
        VStack(spacing: 48) {
            Spacer()
            GlassEffectContainer(spacing: 24) {
                HStack(spacing: 24) {
                    button("Previous Track", systemImage: "backward.fill", size: 28) { client.send(.media(.previousTrack)) }
                    button("Play or Pause", systemImage: "playpause.fill", size: 44) { client.send(.media(.playPause)) }
                    button("Next Track", systemImage: "forward.fill", size: 28) { client.send(.media(.nextTrack)) }
                }
            }

            if let volume = client.status.volume {
                VStack(spacing: 16) {
                    Slider(
                        value: Binding(
                            get: { draggedVolume ?? volume },
                            set: { newValue in
                                draggedVolume = newValue
                                client.send(.setVolume(newValue))
                            }
                        ),
                        in: 0...1
                    ) {
                        Text("Volume")
                    } minimumValueLabel: {
                        Image(systemName: "speaker.fill")
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3.fill")
                    } onEditingChanged: { isEditing in
                        isDraggingVolume = isEditing
                        guard !isEditing else { return }
                        // Keep the slider in place until the Mac has reported the new volume.
                        Task {
                            try? await Task.sleep(for: .milliseconds(500))
                            if !isDraggingVolume { draggedVolume = nil }
                        }
                    }
                    if let isMuted = client.status.isMuted {
                        Button(isMuted ? "Unmute" : "Mute", systemImage: isMuted ? "speaker.wave.2" : "speaker.slash") {
                            client.send(.media(.mute))
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(24)
                .glassEffect(in: .rect(cornerRadius: 28))
            } else {
                Text("This Mac’s sound output has no volume control.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
    }

    private func button(_ title: String, systemImage: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size))
                .frame(width: size * 2, height: size * 2)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(title)
    }
}
