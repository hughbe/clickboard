import ClickboardKit
import Communicate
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
            .sheet(isPresented: Binding(
                get: { if case .pairing = client.state { true } else { false } },
                set: { if !$0, case .pairing = client.state { client.disconnect() } }
            )) {
                PairingView()
            }
            .task {
                do {
                    for try await peers in client.communicator.peers() {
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

/// Asks for the code that the Mac shows the first time this phone connects to it.
struct PairingView: View {
    @Environment(RemoteClient.self) private var client
    @State private var code = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "lock.laptopcomputer")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                    .padding(.top, 32)
                Text("Enter the code shown on \(client.state.name ?? "the Mac")")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("Pairing lets this iPhone control the Mac. You only need to do it once.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                TextField("000000", text: $code)
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($isFocused)
                    .padding(.vertical, 12)
                    .glassEffect(in: .rect(cornerRadius: 20))
                    .onChange(of: code) { _, new in
                        // Some keyboards type other digits, such as Arabic ones. The Mac expects 0 to 9.
                        let digits = String(new.compactMap(\.wholeNumberValue).filter { $0 < 10 }.map(String.init).joined().prefix(Clickboard.pairingCodeLength))
                        if digits != new { code = digits }
                        if digits.count == Clickboard.pairingCodeLength {
                            client.pair(code: digits)
                            code = ""
                        }
                    }

                if case .pairing(_, let attemptsLeft?) = client.state {
                    Text(attemptsLeft == 1 ? "That code was wrong. You have 1 more try." : "That code was wrong. You have \(attemptsLeft) more tries.")
                        .foregroundStyle(.red)
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { client.disconnect() }
                }
            }
            .onAppear { isFocused = true }
        }
        .interactiveDismissDisabled()
    }
}
