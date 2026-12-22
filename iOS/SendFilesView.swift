import ClickboardKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Sends photos, videos and other files to the Mac's Downloads folder.
///
/// The files travel on a connection of their own, so the remote keeps working.
struct SendFilesView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @State private var photos: [PhotosPickerItem] = []
    @State private var isChoosingFiles = false
    @State private var sender = ItemSender()
    @State private var alert: String?

    private var macName: String { client.state.name ?? "the Mac" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $photos, maxSelectionCount: 50, selectionBehavior: .ordered, preferredItemEncoding: .current) {
                        Label("Photos and Videos", systemImage: "photo.on.rectangle")
                    }
                    Button("Files", systemImage: "folder") { isChoosingFiles = true }
                } footer: {
                    Text("What you choose is saved in the Downloads folder on \(macName).")
                }
                .disabled(sender.isSending || !client.isConnected)

                if !sender.items.isEmpty {
                    Section {
                        ForEach(sender.items) { ItemRow(item: $0) }
                    } footer: {
                        if sender.isSending {
                            Text("Keep Clickboard open until everything has been sent. If the Mac asks whether Clickboard may use the Downloads folder, allow it there.")
                        }
                    }
                }
            }
            .navigationTitle("Send Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if sender.isSending {
                        Button("Stop") { sender.stop() }
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): send(urls.map(Self.item))
                case .failure(let error): alert = error.localizedDescription
                }
            }
            .alert("Send Files", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
                Button("OK") {}
            } message: {
                Text(alert ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(sender.isSending)
        .sensoryFeedback(.success, trigger: sender.successes) { _, _ in haptics }
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            send(photos.enumerated().map { Self.item($1, number: $0 + 1) })
            photos = []
        }
        .onChange(of: sender.isSending) {
            // iOS suspends the app soon after the screen turns off.
            UIApplication.shared.isIdleTimerDisabled = sender.isSending
        }
        .onChange(of: sender.failure) { alert = sender.failure }
        .onDisappear {
            sender.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func send(_ items: [ItemSender.Item]) {
        sender.send(items) { try await client.openTask() }
    }

    private static func item(_ photo: PhotosPickerItem, number: Int) -> ItemSender.Item {
        let isVideo = photo.supportedContentTypes.contains { $0.conforms(to: .movie) }
        return .init(name: "\(isVideo ? "Video" : "Photo") \(number)", symbol: isVideo ? "video" : "photo") {
            guard let file = try? await photo.loadTransferable(type: PickedMedia.self) else {
                throw MacTaskError("This device can’t read the item. It may still be in iCloud.")
            }
            return .file(file.copy.url, whenDone: file.copy.delete)
        }
    }

    private static func item(_ url: URL) -> ItemSender.Item {
        .init(name: url.lastPathComponent, symbol: "doc") {
            let isScoped = url.startAccessingSecurityScopedResource()
            return .file(url) { if isScoped { url.stopAccessingSecurityScopedResource() } }
        }
    }
}

/// A copy of a photo or video from the library, in its original format.
nonisolated private struct PickedMedia: Transferable {
    let copy: TemporaryCopy

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedMedia(copy: TemporaryCopy(of: $0.file)) }
        FileRepresentation(importedContentType: .image) { try PickedMedia(copy: TemporaryCopy(of: $0.file)) }
    }
}
