import ClickboardKit
import Communicate
import CommunicateUI
import SwiftUI

/// Lists the Macs running Clickboard on this network, and asks for the pairing code when a Mac
/// wants one.
struct ConnectView: View {
    @Environment(RemoteClient.self) private var client
    @State private var peers: [Peer] = []
    @State private var browseError: String?
    @State private var isEnteringAddress = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if peers.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Looking for Macs…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(peers) { peer in
                        Button {
                            client.connect(to: peer)
                        } label: {
                            Label(peer.name, systemImage: "macbook")
                        }
                        .disabled(client.state != .disconnected)
                    }
                } header: {
                    Text("Macs on This Network")
                } footer: {
                    if let browseError {
                        Text(browseError)
                    }
                }

                Section {
                    Button("Connect by Address…", systemImage: "network") {
                        isEnteringAddress = true
                    }
                } footer: {
                    Text("To connect without searching, scan the QR code in Clickboard’s menu on the Mac with the Camera app.")
                }

                if !client.trustedMacs.all.isEmpty {
                    Section {
                        ForEach(client.trustedMacs.mostRecentFirst) { mac in
                            PairedMacRow(mac: mac)
                                .swipeActions(allowsFullSwipe: false) {
                                    Button("Forget", systemImage: "trash", role: .destructive) {
                                        withAnimation { client.forget(mac) }
                                    }
                                }
                        }
                    } header: {
                        Text("Paired Macs")
                    } footer: {
                        Text("Swipe left on a Mac to forget it. To connect to it again, you’ll need a new pairing code.")
                    }
                }

                Section("Set Up") {
                    Text("Run the Clickboard app on your Mac. It adds an icon to the menu bar and shows up here when both devices are on the same Wi-Fi network.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Clickboard")
            .safeAreaInset(edge: .bottom) {
                if case .connecting(let name) = client.state {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting to \(name)…")
                            .lineLimit(1)
                        Spacer()
                        Button("Cancel") { client.disconnect() }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .glassEffect(in: .capsule)
                    .padding(.horizontal)
                }
            }
            .sheet(isPresented: $isEnteringAddress) {
                AddressView()
            }
            .pairingPrompt(client.pairing)
            .task {
                do {
                    for try await peers in client.communicator.browse() {
                        self.peers = peers
                        browseError = nil
                    }
                } catch {
                    browseError = "Clickboard can’t search the network. Check that Local Network access is turned on for Clickboard in Settings > Privacy & Security."
                }
            }
        }
    }
}

/// A Mac that this iPhone can connect to without a code, even if it isn't on this network now.
private struct PairedMacRow: View {
    let mac: TrustedDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(mac.name)
            Text("Last connected \(mac.lastConnectedAt ?? mac.pairedAt, format: Date.FormatStyle(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Connects to a Mac by its IP address and port, as shown in the Mac app's menu.
struct AddressView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lastHost") private var host = ""
    @AppStorage("lastPort") private var port = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("IP Address", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                } footer: {
                    Text("Clickboard’s menu on the Mac shows its address and port.")
                }
            }
            .navigationTitle("Connect by Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", role: .confirm) {
                        guard let port = UInt16(port) else { return }
                        client.connect(host: host.trimmingCharacters(in: .whitespaces), port: port)
                        dismiss()
                    }
                    .disabled(host.isEmpty || UInt16(port) == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
