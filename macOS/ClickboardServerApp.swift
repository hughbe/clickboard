import AppKit
import ClickboardKit
import ClickboardServer
import Communicate
import CommunicateUI
import SwiftUI

/// The Mac half of Clickboard. It lives in the menu bar and carries out what paired iPhones ask.
@main
struct ClickboardServerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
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
            trustedDevices: TrustedDevices()
        )
        if case .failure(let error) = identity { keychainProblem = error.localizedDescription }
        server.start()
        _host = State(initialValue: host)
        _server = State(initialValue: server)
        delegate.server = server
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

/// Tells the connected iPhones when the app quits or the Mac goes to sleep. Otherwise they would keep
/// trying to connect again, which can wake a Mac that sleeps.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var server: RemoteServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let sleeps = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.willSleepNotification).map { _ in }
        Task {
            for await _ in sleeps { await server?.disconnectAll() }
        }
        // The icon appears a moment after the app starts, and again on each display that the user connects.
        acceptDrops()
        let displayChanges = NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification).map { _ in }
        Task {
            for await _ in displayChanges { acceptDrops() }
        }
        let spaceChanges = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.activeSpaceDidChangeNotification).map { _ in }
        Task {
            for await _ in spaceChanges { acceptDrops() }
        }
    }

    /// Lets the user drop files on the menu bar icon.
    private func acceptDrops() {
        Task {
            for _ in 0..<5 {
                MenuBarDropView.install { files in
                    if let server = self.server { FileSending.send(files, on: server) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let server, !server.clients.isEmpty else { return .terminateNow }
        Task {
            await server.disconnectAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// The menu bar icon. It is always on screen, so it also opens the pairing window when an
/// iPhone asks to pair.
private struct MenuBarIcon: View {
    @Environment(RemoteServer.self) private var server
    @Environment(\.openWindow) private var openWindow

    private var symbol: String {
        if !server.outgoingFiles.allSatisfy(\.isDone) { return "arrow.up.circle" }
        // The panel says what went wrong.
        if server.outgoingFiles.contains(where: { if case .failed = $0.state { true } else { false } }) { return "exclamationmark.triangle" }
        return server.clients.isEmpty ? "cursorarrow" : "cursorarrow.motionlines"
    }

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel("Clickboard")
            .onChange(of: server.pairing.requests.count) { old, new in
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
            ForEach(server.pairing.requests) { request in
                PairingCodeView(host: server.pairing, request: request)
            }
            Text("A paired iPhone or iPad can control this Mac. Allow only your own.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(width: 380)
        .onChange(of: server.pairing.requests.isEmpty) { _, isEmpty in
            if isEmpty { dismissWindow(id: Self.id) }
        }
    }
}
