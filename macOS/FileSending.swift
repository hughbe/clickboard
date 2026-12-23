import AppKit
import ClickboardServer
import SwiftUI

/// Lets the user send files to a connected iPhone or iPad.
@MainActor
enum FileSending {
    /// The menu's items don't keep this alive themselves.
    private static var chooser: DeviceChooser?

    /// Asks which files to send.
    static func chooseFiles(for client: RemoteServer.Client, on server: RemoteServer) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose files to send to \(client.name)."
        panel.prompt = "Send"
        // This app has no Dock icon, so its windows would open behind the others.
        NSApp.activate()
        panel.begin { response in
            guard response == .OK else { return }
            server.send(panel.urls, to: client)
        }
    }

    /// Sends files that the user dropped on the menu bar icon. Asks where to if several devices are connected.
    static func send(_ files: [URL], on server: RemoteServer) {
        switch server.clients.count {
        case 0:
            let alert = NSAlert()
            alert.messageText = "No iPhone or iPad Is Connected"
            alert.informativeText = "Open Clickboard on it and connect to this Mac. Then drop the files again."
            NSApp.activate()
            alert.runModal()
        case 1:
            server.send(files, to: server.clients[0])
        default:
            chooser = DeviceChooser { server.send(files, to: $0) }
            let menu = NSMenu()
            for client in server.clients {
                let item = NSMenuItem(title: "Send to \(client.name)", action: #selector(DeviceChooser.choose), keyEquivalent: "")
                item.target = chooser
                item.representedObject = client
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    /// Receives the choice from a menu.
    private final class DeviceChooser: NSObject {
        private let onChoose: (RemoteServer.Client) -> Void

        init(onChoose: @escaping (RemoteServer.Client) -> Void) { self.onChoose = onChoose }

        @objc func choose(_ item: NSMenuItem) {
            if let client = item.representedObject as? RemoteServer.Client { onChoose(client) }
        }
    }
}

/// Accepts files that the user drops on the menu bar icon. SwiftUI's `MenuBarExtra` can't do that itself.
final class MenuBarDropView: NSView {
    private let onDrop: ([URL]) -> Void

    /// Covers the menu bar icon with a view that accepts files, on each display where it isn't covered yet.
    static func install(onDrop: @escaping ([URL]) -> Void) {
        for window in NSApp.windows where window.className.contains("StatusBar") {
            guard let content = window.contentView, !content.subviews.contains(where: { $0 is MenuBarDropView }) else { continue }
            let view = MenuBarDropView(frame: content.bounds, onDrop: onDrop)
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
    }

    private init(frame: NSRect, onDrop: @escaping ([URL]) -> Void) {
        self.onDrop = onDrop
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Lets clicks through to the icon. This doesn't affect what the user drags.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(in: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = files(in: sender)
        guard !files.isEmpty else { return false }
        // The other app waits until this returns, so an alert must not open yet.
        DispatchQueue.main.async { self.onDrop(files) }
        return true
    }

    private func files(in info: any NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

/// The button that sends files, and what has become of the ones that were sent.
struct FilesSection: View {
    @Environment(RemoteServer.self) private var server

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if server.clients.count == 1 {
                Button("Send Files…", systemImage: "square.and.arrow.up") { choose(for: server.clients[0]) }
            } else if !server.clients.isEmpty {
                Menu("Send Files…", systemImage: "square.and.arrow.up") {
                    ForEach(server.clients) { client in
                        Button(client.name) { choose(for: client) }
                    }
                }
                .fixedSize()
            }
            // Only the last few, because the panel can't scroll.
            ForEach(server.outgoingFiles.suffix(5)) { FileRow(file: $0) }
            if !server.outgoingFiles.isEmpty {
                Button(server.outgoingFiles.allSatisfy(\.isDone) ? "Clear" : "Stop") { server.clearFiles() }
                    .controlSize(.small)
            }
        }
    }

    private func choose(for client: RemoteServer.Client) {
        FileSending.chooseFiles(for: client, on: server)
    }
}

private struct FileRow: View {
    let file: RemoteServer.OutgoingFile

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(file.offer.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if file.state == .sent {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Sent")
                }
            }
            switch file.state {
            case .waiting: caption("Waiting for \(file.phoneName)")
            case .sending(let progress): ProgressView(value: progress)
            case .sent: EmptyView()
            case .failed(let message): caption(message).foregroundStyle(.red)
            }
        }
    }

    private func caption(_ text: String) -> Text {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}
