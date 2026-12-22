import AppKit
import ClickboardKit
import ClickboardServer
import SwiftUI

/// The Mac half of Clickboard. It lives in the menu bar and carries out what paired iPhones ask.
@main
struct ClickboardServerApp: App {
    @State private var host: MacHostController
    @State private var server: RemoteServer

    init() {
        let host = MacHostController()
        let info = ServerInfo(id: Self.serverID, name: Host.current().localizedName ?? "Mac")
        let server = RemoteServer(info: info, host: host, pairing: PairingStore())
        server.start()
        _host = State(initialValue: host)
        _server = State(initialValue: server)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environment(host)
                .environment(server)
        } label: {
            MenuBarIcon()
                .environment(server)
        }
        .menuBarExtraStyle(.window)

        Window("Pair with Clickboard", id: PairingWindow.id) {
            PairingWindow()
                .environment(server)
        }
        .windowResizability(.contentSize)
        // Keeps the code visible. macOS usually ignores a request to activate an app that the
        // user isn't using, so the window would otherwise open behind the others.
        .windowLevel(.floating)
        .defaultPosition(.center)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }

    /// The identifier phones save their tokens under. Created the first time the app runs.
    private static var serverID: UUID {
        let key = "serverID"
        if let id = UserDefaults.standard.string(forKey: key).flatMap(UUID.init) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }
}

/// The menu bar icon. It is always on screen, so it also opens the pairing window when an
/// iPhone asks to pair.
private struct MenuBarIcon: View {
    @Environment(RemoteServer.self) private var server
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: server.clients.contains(where: \.isAuthenticated) ? "cursorarrow.motionlines" : "cursorarrow")
            .accessibilityLabel("Clickboard")
            .onChange(of: server.pairingRequests.count) { old, new in
                guard new > old else { return }
                openWindow(id: PairingWindow.id)
            }
    }
}

/// Shows the code to type on an iPhone that wants to pair.
struct PairingWindow: View {
    static let id = "pairing"

    @Environment(RemoteServer.self) private var server
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 20) {
            ForEach(server.pairingRequests) { request in
                PairingCode(request: request)
            }
            Text("Type this code on the iPhone to let it control this Mac. If you didn’t ask to connect, ignore it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(width: 380)
        .onChange(of: server.pairingRequests.isEmpty) { _, isEmpty in
            if isEmpty { dismissWindow(id: Self.id) }
        }
    }
}

struct PairingCode: View {
    let request: RemoteServer.PairingRequest

    var body: some View {
        VStack(spacing: 8) {
            Text("“\(request.deviceName)” wants to pair")
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(request.code)
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityLabel(request.code.map(String.init).joined(separator: " "))
        }
    }
}
