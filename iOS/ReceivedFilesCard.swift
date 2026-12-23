import ClickboardKit
import QuickLook
import SwiftUI

/// Shows the files that the user sends from the Mac, while they arrive and until the user closes the card.
struct ReceivedFilesCard: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.haptics) private var haptics = true
    /// The file that the user looks at.
    @State private var preview: URL?

    private var items: [FileInbox.Item] { client.inbox?.items ?? [] }

    private var saved: [URL] {
        items.compactMap { if case .saved(let url) = $0.state { url } else { nil } }
    }

    private var failures: [String] {
        items.compactMap { if case .failed(let message) = $0.state { message } else { nil } }
    }

    /// The file that is arriving, and how much of it has.
    private var current: (name: String, progress: Double)? {
        for case .receiving(let progress) in items.map(\.state) {
            guard let item = items.first(where: { $0.state == .receiving(progress) }) else { continue }
            return (item.file.name, progress)
        }
        return nil
    }

    var body: some View {
        if !items.isEmpty {
            card
                .sensoryFeedback(.success, trigger: saved.count) { old, new in haptics && new > old }
                .quickLookPreview($preview, in: saved)
        }
    }

    private var card: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                if let current {
                    title(current.name)
                    ProgressView(value: current.progress)
                        // iOS suspends the app soon after the screen turns off.
                        .keepsScreenOn()
                } else if !saved.isEmpty {
                    title(saved.count == 1 ? saved[0].lastPathComponent : "\(saved.count) files")
                    Text("Saved in the Files app")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let failure = failures.last {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            Spacer(minLength: 0)
            if current == nil, let last = saved.last {
                Button("Open") { preview = last }
                    .buttonStyle(.glass)
            }
            Button(current == nil ? "Close" : "Stop", systemImage: "xmark") { client.clearInbox() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        }
        .padding(12)
        .glassEffect(in: .rect(cornerRadius: 16))
        .padding(.horizontal)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
