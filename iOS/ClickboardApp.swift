import ClickboardKit
import SwiftUI

@main
struct ClickboardApp: App {
    @State private var client = RemoteClient(name: UIDevice.current.name)
    @State private var link: ConnectionLink?

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                .onOpenURL { link = ConnectionLink($0) }
                // Any web page can contain such a link, so ask before connecting.
                .alert(
                    "Connect to \(link?.name ?? "this Mac")?",
                    isPresented: Binding(get: { link != nil }, set: { if !$0 { link = nil } }),
                    presenting: link
                ) { link in
                    Button("Connect") { client.connect(host: link.host, port: link.port, name: link.name) }
                    Button("Cancel", role: .cancel) {}
                } message: { link in
                    Text("The link leads to \(link.host). Only connect if you scanned the code on your own Mac.")
                }
        }
    }
}

/// A link from the QR code in the Mac app's menu, such as
/// `clickboard://connect?host=192.168.1.20&port=52100&name=Studio`.
struct ConnectionLink {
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
            case .disconnected, .connecting:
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
