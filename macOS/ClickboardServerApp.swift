import AppKit
import ClickboardKit
import ClickboardServer
import Communicate
import SwiftUI

/// The Mac half of Clickboard. It lives in the menu bar and carries out what paired iPhones ask.
@main
struct ClickboardServerApp: App {
    @State private var host: MacHostController
    @State private var server: RemoteServer
    /// Why the key that identifies this Mac couldn't be read, if it couldn't.
    private var keychainProblem: String?

    init() {
        let host = MacHostController()
        // Without the saved key, phones can't recognize this Mac and have to pair again. The menu
        // says so.
        let identity = Result { try DeviceIdentity.stored(in: "Clickboard Server") }
        let server = RemoteServer(
            name: Host.current().localizedName ?? "Mac",
            identity: (try? identity.get()) ?? DeviceIdentity(),
            host: host,
            pairing: PairingStore()
        )
        if case .failure(let error) = identity { keychainProblem = error.localizedDescription }
        server.start()
        _host = State(initialValue: host)
        _server = State(initialValue: server)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(keychainProblem: keychainProblem)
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
