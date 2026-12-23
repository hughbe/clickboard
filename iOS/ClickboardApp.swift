import ClickboardKit
import SwiftUI

@main
struct ClickboardApp: App {
    @State private var client = RemoteClient(name: Phone.name, identity: Phone.identity, trustedMacs: Phone.trustedMacs, inbox: FileInbox(folder: .documentsDirectory), defaults: .shared)
    @State private var link: ConnectionLink?
    /// The link that the user agreed to follow, until the sheet that asked has closed.
    @State private var acceptedLink: ConnectionLink?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // A tap on the Watch or the Lock Screen also starts the app, in the background, and then nothing appears.
        WatchRemote.shared.start()
        LockScreenPresenter.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .reportsDeviceDetails()
                .environment(client)
                .onOpenURL { link = ConnectionLink($0) }
                // Any web page can contain such a link, so ask before connecting. Connecting waits until the
                // sheet has closed, because iOS can't open the sheet for the pairing code before that.
                .sheet(item: $link, onDismiss: connectToAcceptedLink) { link in
                    LinkView(link: link) { acceptedLink = link }
                        .presentationDetents([.medium])
                }
        }
        // Not in `init`, because quick access also starts the app, in the background.
        .onChange(of: scenePhase, initial: true) {
            guard scenePhase == .active else { return }
            _ = FailedButtons.removeAll()
            LockScreenPresenter.shared.endIfClosed()
            ClickboardShortcuts.buttonsDidChange()
        }
        // The Watch controls the Mac that was connected last, and shows its name.
        .onChange(of: client.trustedMacs.mostRecentFirst.first?.id) { WatchRemote.shared.update() }
    }

    private func connectToAcceptedLink() {
        guard let link = acceptedLink else { return }
        acceptedLink = nil
        client.connect(host: link.host, port: link.port, name: link.name)
    }
}

/// Asks whether to connect to the Mac that a link leads to.
private struct LinkView: View {
    let link: ConnectionLink
    let onAccept: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "desktopcomputer")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("Connect to \(link.name)?")
                .font(.title2.bold())
            Text("The link leads to \(link.host). Only connect if you scanned the code on your own Mac.")
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                onAccept()
                dismiss()
            } label: {
                Text("Connect").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
        }
        .controlSize(.large)
        .multilineTextAlignment(.center)
        .padding(24)
    }
}

/// A link from the QR code in the Mac app's menu, such as
/// `clickboard://connect?host=192.168.1.20&port=52100&name=Studio`.
struct ConnectionLink: Identifiable {
    let id = UUID()
    var host: String
    var port: UInt16
    var name: String

    /// Reads a link, or returns `nil` if it isn't one of Clickboard's.
    init?(_ url: URL) {
        guard url.scheme == Clickboard.urlScheme, url.host() == "connect",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let host = items.first(where: { $0.name == "host" })?.value,
              let port = items.first(where: { $0.name == "port" })?.value.flatMap(UInt16.init)
        else { return nil }
        self.host = host
        self.port = port
        name = items.first { $0.name == "name" }?.value ?? host
    }
}

/// Shows the list of Macs until the phone is connected, then the remote control.
struct RootView: View {
    @Environment(RemoteClient.self) private var client

    var body: some View {
        @Bindable var client = client
        Group {
            switch client.state {
            case .connected, .reconnecting:
                RemoteView()
            case .disconnected, .connecting, .waking:
                ConnectView()
            }
        }
        .animation(.default, value: client.state.mac?.id)
        .alert("Clickboard", isPresented: Binding(
            get: { client.alert != nil },
            set: { if !$0 { client.alert = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(client.alert ?? "")
        }
    }
}
