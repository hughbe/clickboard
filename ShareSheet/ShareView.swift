import ClickboardKit
import Communicate
import SwiftUI

/// Sends what the user shared to a Mac, straight away unless there are several Macs to choose from.
struct ShareView: View {
    let items: [ItemSender.Item]
    let sender: ItemSender
    let onFinish: () -> Void

    @State private var mac: TrustedDevice?
    private let macs = Phone.recentMacs

    var body: some View {
        NavigationStack {
            Group {
                if macs.isEmpty {
                    ContentUnavailableView(
                        "No Mac Yet", systemImage: "desktopcomputer",
                        description: Text("Open Clickboard and connect to your Mac first. Then you can share to it.")
                    )
                } else if items.isEmpty {
                    ContentUnavailableView(
                        "Nothing to Send", systemImage: "questionmark.folder",
                        description: Text("Clickboard can send photos, videos, files and web links.")
                    )
                } else if mac == nil {
                    List {
                        Section("Choose a Mac") {
                            ForEach(macs) { mac in
                                Button(mac.name, systemImage: "desktopcomputer") { send(items, to: mac) }
                            }
                        }
                    }
                } else {
                    progress
                }
            }
            .navigationTitle(mac.map { "Send to \($0.name)" } ?? "Clickboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if sender.isSending {
                        Button("Stop") { sender.stop() }
                    } else if mac != nil {
                        Button("Done", action: onFinish)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    if mac == nil { Button("Cancel", action: onFinish) }
                }
            }
        }
        .sensoryFeedback(.success, trigger: sender.successes)
        .onAppear {
            if macs.count == 1, !items.isEmpty { send(items, to: macs[0]) }
        }
        .task(id: sender.successes) {
            // Leave the ticks on screen for long enough to see them.
            guard sender.successes > 0, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            onFinish()
        }
    }

    private var progress: some View {
        List {
            Section {
                ForEach(sender.items) { ItemRow(item: $0) }
            } footer: {
                if sender.isConnecting {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Connecting to \(mac?.name ?? "the Mac")…")
                    }
                } else if sender.isSending, !sender.items.allSatisfy(\.isLink) {
                    Text("Keep this open until everything has been sent. If the Mac asks whether Clickboard may use the Downloads folder, allow it there.")
                }
            }
            if !sender.isSending, sender.items.contains(where: { $0.state != .sent }), let mac {
                Section {
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        send(sender.items.filter { $0.state != .sent }, to: mac)
                    }
                } footer: {
                    Text(sender.failure ?? "")
                }
            }
        }
    }

    private func send(_ items: [ItemSender.Item], to mac: TrustedDevice) {
        self.mac = mac
        sender.send(items) { try await Phone.connect(to: mac) }
    }
}
