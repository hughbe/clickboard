import ClickboardKit
import SwiftUI
import UniformTypeIdentifiers

/// Copies the iPhone's clipboard to the Mac, or the Mac's to the iPhone.
///
/// Nothing is read or sent until the user taps a button.
struct ClipboardView: View {
    private enum Direction { case toMac, fromMac }

    private enum Progress {
        case idle
        case copying(Direction)
        case copied(ClipboardItem, Direction)
        case failed(String)
    }

    /// How long the iPhone keeps an item that is marked as private.
    private static let privateItemLifetime = Duration.seconds(120)

    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @State private var progress = Progress.idle
    @State private var copying: Task<Void, Never>?
    @State private var copies = 0

    private var macName: String { client.state.name ?? "the Mac" }

    private var isCopying: Bool {
        if case .copying = progress { true } else { false }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Send to Mac") {
                        // The system's own button, so iOS doesn't ask whether the app may read the
                        // clipboard. It is always called Paste.
                        PasteButton(supportedContentTypes: [.plainText, .image, .url]) { providers in
                            guard let provider = providers.first else { return }
                            sendToMac(provider)
                        }
                        .buttonBorderShape(.capsule)
                    }
                    HStack {
                        Text("Get from Mac")
                            .accessibilityHidden(true)
                        Spacer()
                        Button(action: copyFromMac) {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.on.doc")
                                Text("Copy")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel("Get from Mac")
                    }
                } footer: {
                    Text("Paste puts what you copied on this device on \(macName)’s clipboard. Copy does the opposite.")
                }

                result
            }
            .disabled(isCopying || !client.isConnected)
            .navigationTitle("Shared Clipboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sensoryFeedback(.success, trigger: copies) { _, _ in haptics }
        .onDisappear { copying?.cancel() }
    }

    @ViewBuilder
    private var result: some View {
        switch progress {
        case .idle:
            EmptyView()
        case .copying(let direction):
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(direction == .toMac ? "Copying to \(macName)…" : "Copying from \(macName)…")
                }
            } footer: {
                if direction == .fromMac {
                    Text("If the Mac asks whether Clickboard Server may paste, allow it there.")
                }
            }
        case .copied(let item, let direction):
            Section {
                ClipboardPreview(item: item)
            } header: {
                Text(direction == .toMac ? "Now on \(macName)" : "Now on this device")
            } footer: {
                if item.isPrivate {
                    Text("The app that copied this marked it as private. This device removes it from the clipboard after two minutes.")
                }
            }
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func sendToMac(_ provider: NSItemProvider) {
        copy(.toMac) {
            let item = try await provider.clipboardItem()
            try await client.sendToClipboard(item)
            return item
        }
    }

    private func copyFromMac() {
        copy(.fromMac) {
            let item = try await client.clipboardItem()
            try UIPasteboard.general.replaceContents(with: item, privateItemLifetime: Self.privateItemLifetime)
            return item
        }
    }

    private func copy(_ direction: Direction, action: @escaping () async throws -> ClipboardItem) {
        progress = .copying(direction)
        copying = Task {
            do {
                progress = .copied(try await action(), direction)
                copies += 1
            } catch is CancellationError {
                progress = .idle
            } catch {
                progress = .failed(error.localizedDescription)
            }
        }
    }
}

/// Shows what was copied, unless it is private.
private struct ClipboardPreview: View {
    let item: ClipboardItem

    var body: some View {
        if item.isPrivate {
            Label("Private item", systemImage: "lock")
        } else {
            switch item.content {
            case .text(let text):
                // A long text would take a while to lay out.
                Text(text.prefix(500))
                    .lineLimit(5)
            case .link(let url):
                Label(url.absoluteString, systemImage: "link")
                    .lineLimit(2)
            case .picture(let data):
                if let picture = Picture.decode(data, maximumPixels: 800) {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 88)
                        .clipShape(.rect(cornerRadius: 8))
                        .accessibilityElement()
                        .accessibilityLabel("Picture")
                }
            }
        }
    }
}

extension NSItemProvider {
    /// Reads what was copied. Apps often copy the same thing in several forms, so this chooses the
    /// most useful one: text, then a picture, then a link.
    fileprivate func clipboardItem() async throws -> ClipboardItem {
        if hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let text = try await load(String.self)
            let isLink = hasItemConformingToTypeIdentifier(UTType.url.identifier)
            let isPicture = hasItemConformingToTypeIdentifier(UTType.image.identifier)
            // A browser that copies a picture or a link adds its address as text.
            if !(isLink || isPicture) || URL(string: text)?.scheme == nil { return ClipboardItem(.text(text)) }
        }
        if hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            return ClipboardItem(.picture(try await loadData(of: .image)))
        }
        return ClipboardItem(.link(try await load(URL.self)))
    }

    private func load<Value: _ObjectiveCBridgeable & Sendable>(_ type: Value.Type) async throws -> Value where Value._ObjectiveCType: NSItemProviderReading {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: type) { value, error in
                continuation.resume(with: Self.result(value, error))
            }
        }
    }

    private func loadData(of type: UTType) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadDataRepresentation(for: type) { data, error in
                continuation.resume(with: Self.result(data, error))
            }
        }
    }

    private nonisolated static func result<Value>(_ value: Value?, _ error: (any Error)?) -> Result<Value, any Error> {
        value.map { .success($0) } ?? .failure(error ?? ClipboardError("Clickboard can’t read what is on the clipboard."))
    }
}

extension UIPasteboard {
    /// Puts an item from the Mac on the clipboard. A private one stays on this iPhone and is removed
    /// after `privateItemLifetime`.
    fileprivate func replaceContents(with item: ClipboardItem, privateItemLifetime: Duration) throws {
        let contents: [String: Any]
        switch item.content {
        case .text(let text):
            contents = [UTType.utf8PlainText.identifier: text]
        case .link(let url):
            contents = [UTType.url.identifier: url, UTType.utf8PlainText.identifier: url.absoluteString]
        case .picture(let data):
            guard let type = Picture.commonType(of: data) else { throw ClipboardError("This device can’t read the picture.") }
            contents = [type.identifier: data]
        }
        let options: [OptionsKey: Any] = item.isPrivate
            ? [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: TimeInterval(privateItemLifetime.components.seconds))]
            : [:]
        setItems([contents], options: options)
    }
}
