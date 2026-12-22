import ClickboardKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Sends photos, videos and other files to the Mac's Downloads folder.
///
/// The files travel on a connection of their own, so the remote keeps working.
struct SendFilesView: View {
    private enum Source {
        case photo(PhotosPickerItem)
        case file(URL)
    }

    private struct Row: Identifiable {
        enum State: Equatable {
            case waiting
            case sending(Double)
            case sent
            case failed(String)
        }

        let id = UUID()
        var name: String
        var symbol: String
        var state = State.waiting
    }

    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @State private var photos: [PhotosPickerItem] = []
    @State private var isChoosingFiles = false
    @State private var rows: [Row] = []
    @State private var sending: Task<Void, Never>?
    @State private var alert: String?
    @State private var finished = 0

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
                .disabled(sending != nil || !client.isConnected)

                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { RowView(name: $0.name, symbol: $0.symbol, state: $0.state) }
                    } footer: {
                        if sending != nil {
                            Text("Keep Clickboard open until everything has been sent. If the Mac asks whether Clickboard may use the Downloads folder, allow it there.")
                        }
                    }
                }
            }
            .navigationTitle("Send Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if sending == nil {
                        Button("Done") { dismiss() }
                    } else {
                        Button("Stop") { sending?.cancel() }
                    }
                }
            }
            .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): send(urls.map(Source.file))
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
        .interactiveDismissDisabled(sending != nil)
        .sensoryFeedback(.success, trigger: finished) { _, _ in haptics }
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            send(photos.map(Source.photo))
            photos = []
        }
        .onChange(of: sending != nil) { _, isSending in
            // iOS suspends the app soon after the screen turns off.
            UIApplication.shared.isIdleTimerDisabled = isSending
        }
        .onDisappear {
            sending?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func send(_ sources: [Source]) {
        guard sending == nil, !sources.isEmpty else { return }
        rows = sources.enumerated().map { index, source in
            switch source {
            case .photo(let item):
                let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                return Row(name: "\(isVideo ? "Video" : "Photo") \(index + 1)", symbol: isVideo ? "video" : "photo")
            case .file(let url):
                return Row(name: url.lastPathComponent, symbol: "doc")
            }
        }
        sending = Task {
            defer { sending = nil }
            do {
                let task = try await client.openTask()
                // Closing waits for the Mac, and the screen shouldn't.
                defer { Task { await task.close() } }
                for (index, source) in sources.enumerated() where !Task.isCancelled {
                    await send(source, at: index, using: task)
                }
            } catch {
                if !(error is CancellationError) { alert = error.localizedDescription }
            }
            for index in rows.indices where rows[index].state != .sent {
                if case .failed = rows[index].state { continue }
                rows[index].state = .failed("Not sent")
            }
            if rows.allSatisfy({ $0.state == .sent }) { finished += 1 }
        }
    }

    private func send(_ source: Source, at index: Int, using task: MacTask) async {
        rows[index].state = .sending(0)
        do {
            switch source {
            case .photo(let item):
                guard let file = try? await item.loadTransferable(type: PickedMedia.self) else {
                    throw MacTaskError("This iPhone can’t read the item. It may still be in iCloud.")
                }
                defer { file.delete() }
                rows[index].name = file.url.lastPathComponent
                try await send(file.url, at: index, using: task)
            case .file(let url):
                let isScoped = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                try await send(url, at: index, using: task)
            }
            rows[index].state = .sent
        } catch is CancellationError {
            // `send(_:)` marks what wasn't sent.
        } catch {
            rows[index].state = .failed(error.localizedDescription)
        }
    }

    private func send(_ url: URL, at index: Int, using task: MacTask) async throws {
        try await task.send(fileAt: url) { rows[index].state = .sending($0) }
    }

    private struct RowView: View {
        let name: String
        let symbol: String
        let state: Row.State

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    switch state {
                    case .sending(let fraction):
                        ProgressView(value: fraction)
                    case .failed(let message):
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    case .waiting, .sent:
                        EmptyView()
                    }
                }
                Spacer(minLength: 0)
                if state == .sent {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Sent")
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A copy of a photo or video from the library, in its original format.
nonisolated private struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedMedia(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedMedia(copying: $0.file) }
    }

    /// Copies the file, because the system deletes its own soon.
    private init(copying file: URL) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }

    func delete() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
