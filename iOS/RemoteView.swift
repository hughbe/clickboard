import ClickboardKit
import SwiftUI

/// The remote control, shown while connected to a Mac. It has a tab for each page, or shows the trackpad
/// beside the others where there is room, as on an iPad.
struct RemoteView: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.background) private var background = Background.none
    @State private var isShowingSettings = false
    @State private var isPresenting = false
    @State private var pendingPowerAction: PowerAction?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Group {
            // A large iPhone on its side is wide enough too, but not tall enough.
            if horizontalSizeClass == .regular, verticalSizeClass == .regular {
                page { WideRemote() }
            } else {
                tabs
            }
        }
        .preferredColorScheme(background.colorScheme)
        .sendsAttachedKeyboard()
        .sheet(isPresented: $isShowingSettings) {
            SettingsView()
        }
        .fullScreenCover(isPresented: $isPresenting) {
            PresentView()
        }
        // An alert, because a confirmation dialog has no Cancel button when it appears as a popover.
        .alert(
            pendingPowerAction.map { "\($0.title) \(client.state.name ?? "the Mac")?" } ?? "",
            isPresented: Binding(get: { pendingPowerAction != nil }, set: { if !$0 { pendingPowerAction = nil } }),
            presenting: pendingPowerAction
        ) { action in
            Button(action.title, role: .destructive) {
                client.send(.power(action))
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Apps with unsaved documents may ask what to do before they quit.")
        }
    }

    private var tabs: some View {
        TabView {
            Tab("Trackpad", systemImage: "rectangle.and.hand.point.up.left") {
                page { TrackpadPage() }
            }
            if UIDevice.current.userInterfaceIdiom == .phone {
                Tab("Air Mouse", systemImage: "iphone.gen3.radiowaves.left.and.right") {
                    page { AirMousePage() }
                }
            }
            Tab("Keyboard", systemImage: "keyboard") {
                page { KeyboardPage() }
            }
            Tab("Buttons", systemImage: "command.square") {
                page { ButtonsPage() }
            }
            Tab("Apps", systemImage: "square.grid.2x2") {
                page { AppsPage() }
            }
        }
    }

    /// Wraps a page in a navigation stack with the shared toolbar and background.
    private func page(@ViewBuilder content: () -> some View) -> some View {
        NavigationStack {
            content()
                .disabled(!client.isConnected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { background.view }
                .safeAreaInset(edge: .top) {
                    VStack(spacing: 8) {
                        ConnectionBanner()
                        ReceivedFilesCard()
                    }
                }
                .navigationTitle(client.state.name ?? "")
                .navigationSubtitle(client.macDetails?.glance ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Disconnect", systemImage: "xmark") {
                client.disconnect()
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Present", systemImage: "play.rectangle") {
                isPresenting = true
            }
            Menu("Power", systemImage: "power") {
                ForEach(PowerAction.allCases) { action in
                    Button(action.title, systemImage: action.systemImage) {
                        if action.needsConfirmation {
                            pendingPowerAction = action
                        } else {
                            client.send(.power(action))
                        }
                    }
                }
            }
            .disabled(!client.isConnected)
            Button("Settings", systemImage: "gearshape") {
                isShowingSettings = true
            }
        }
    }
}

/// The trackpad, with the page that the user chose beside it.
private struct WideRemote: View {
    private enum Page: String, CaseIterable, Identifiable {
        case buttons = "Buttons", keyboard = "Keyboard", apps = "Apps"
        var id: Self { self }
    }

    @SceneStorage("widePage") private var page = Page.buttons

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                TrackpadPage()
                VStack(spacing: 0) {
                    Picker("Page", selection: $page) {
                        ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding([.horizontal, .top])
                    Group {
                        switch page {
                        case .buttons: ButtonsPage()
                        case .keyboard: KeyboardPage()
                        case .apps: AppsPage()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: min(max(proxy.size.width * 0.4, 340), 460))
            }
        }
    }
}

/// Says why the Mac doesn't respond, if it doesn't.
struct ConnectionBanner: View {
    @Environment(RemoteClient.self) private var client

    var body: some View {
        if case .reconnecting(let mac) = client.state {
            ReconnectingBanner(macName: mac.name)
        } else if !client.status.canControlInput {
            AccessibilityBanner(macName: client.state.name ?? "the Mac")
        }
    }
}

/// Explains why nothing happens on the Mac while the phone connects to it again.
struct ReconnectingBanner: View {
    let macName: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("The connection was lost. Reconnecting to \(macName)…")
                .font(.footnote)
        }
        .padding(12)
        .glassEffect(in: .rect(cornerRadius: 16))
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}

/// Explains that the Mac can't move the pointer or type until the user grants access there.
struct AccessibilityBanner: View {
    let macName: String

    var body: some View {
        Label {
            Text("To control \(macName), click Clickboard in its menu bar and allow access.")
                .font(.footnote)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
        }
        .padding(12)
        .glassEffect(in: .rect(cornerRadius: 16))
        .padding(.horizontal)
    }
}

/// A large button that reports when it is pressed and released, so it can hold a mouse button
/// down while the other hand moves the pointer.
struct PressButton: View {
    let title: String
    let onChange: (Bool) -> Void

    @AppStorage(SettingsKey.haptics) private var haptics = true
    @Environment(\.isEnabled) private var isEnabled
    /// Resets by itself when the system cancels the touch, for example for an alert, in which
    /// case the gesture's `onEnded` never runs and the Mac's button would stay down.
    @GestureState private var isPressed = false

    var body: some View {
        RoundedRectangle(cornerRadius: 28)
            .fill(.clear)
            .overlay {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
            }
            .glassEffect(.regular.tint(isPressed ? .accentColor.opacity(0.35) : nil).interactive(), in: .rect(cornerRadius: 28))
            .contentShape(.rect(cornerRadius: 28))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressed) { _, isPressed, _ in isPressed = true }
            )
            .onChange(of: isPressed) { _, pressed in onChange(pressed) }
            .sensoryFeedback(.impact(weight: .light), trigger: isPressed) { _, pressed in haptics && pressed }
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                onChange(true)
                onChange(false)
            }
    }
}

extension View {
    /// Keeps the phone from locking while the view is on screen.
    func keepsScreenOn() -> some View { modifier(ScreenKeeper()) }
}

private struct ScreenKeeper: ViewModifier {
    /// How many views need the screen. One can appear before another has disappeared.
    @MainActor private static var count = 0 {
        didSet { UIApplication.shared.isIdleTimerDisabled = count > 0 }
    }

    func body(content: Content) -> some View {
        content
            .onAppear { Self.count += 1 }
            .onDisappear { Self.count -= 1 }
    }
}

/// The left and right mouse buttons, side by side.
struct MouseButtons: View {
    @Environment(RemoteClient.self) private var client
    /// Called just before a button is pressed or released.
    var onChange: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            PressButton(title: "Left Click") { pressed in
                onChange()
                client.send(.mouse(button: .left, action: pressed ? .press : .release))
            }
            PressButton(title: "Right Click") { pressed in
                onChange()
                client.send(.mouse(button: .right, action: pressed ? .press : .release))
            }
        }
        .frame(height: 88)
    }
}
