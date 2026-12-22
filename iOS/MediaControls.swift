import ClickboardKit
import SwiftUI

/// Controls whatever is playing on the Mac, and its volume.
struct MediaControls: View {
    @Environment(RemoteClient.self) private var client
    /// The slider's position while the user drags it, so that status updates from the Mac
    /// don't move it under their finger.
    @State private var draggedVolume: Double?
    @State private var isDraggingVolume = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 24) {
                button("Previous Track", systemImage: "backward.fill") { client.send(.media(.previousTrack)) }
                button("Play or Pause", systemImage: "playpause.fill") { client.send(.media(.playPause)) }
                button("Next Track", systemImage: "forward.fill") { client.send(.media(.nextTrack)) }
                if let isMuted = client.status.isMuted {
                    button(isMuted ? "Unmute" : "Mute", systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                        client.send(.media(.mute))
                    }
                }
            }

            if let volume = client.status.volume {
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
            } else {
                Text("This Mac’s sound output has no volume control.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .glassEffect(in: .rect(cornerRadius: 28))
    }

    private func button(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .tint(.primary)
        .accessibilityLabel(title)
    }
}
