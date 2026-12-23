import ClickboardKit
import SwiftUI

/// Media controls, and the buttons that the user made.
struct ButtonsPage: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(CustomButtons.settingsKey, store: .shared) private var buttons = CustomButtons()
    @State private var editor: ButtonEditor?
    /// Whether to say which button is running. Most finish before anyone could read that.
    @State private var showsRunningButton = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                MediaControls()
                WindowControls()

                if buttons.all.isEmpty {
                    ContentUnavailableView {
                        Label("Your Buttons", systemImage: "command.square")
                    } description: {
                        Text("Make buttons that press a shortcut, open an app, move a window or type text on your Mac, or do several of these in order.")
                    } actions: {
                        AddButtonMenu { editor = .new($0) }
                            .buttonStyle(.glassProminent)
                    }
                } else {
                    // The buttons that always show come first, so that they stay in place when the app in front changes.
                    VStack(spacing: 12) {
                        HStack {
                            Text("Your Buttons")
                                .font(.headline)
                            Spacer()
                            Button("Edit") { editor = .list }
                                .buttonStyle(.glass)
                        }
                        if let always = buttons.groups.first(where: { $0.app == nil }) {
                            grid(always.buttons)
                        }
                    }
                    if let app = client.status.frontApp, let group = buttons.groups.first(where: { $0.app != nil && $0.app?.bundleID == app.bundleID }) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                if let image = client.appIcons[app.processID].flatMap(UIImage.init(data:)) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .frame(width: 24, height: 24)
                                        .accessibilityHidden(true)
                                }
                                Text(group.app?.name ?? app.name)
                                    .font(.headline)
                            }
                            grid(group.buttons)
                        }
                        .transition(.opacity)
                    }
                    if !otherApps.isEmpty {
                        Text("More buttons show while \(otherApps.formatted(.list(type: .or))) is in front.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding()
            .animation(.snappy, value: client.status.frontApp?.bundleID)
        }
        .safeAreaInset(edge: .bottom) {
            if showsRunningButton, let button = client.runningButton {
                RunningButtonBar(title: button.title) { client.stopRunningButton() }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: showsRunningButton)
        .task(id: client.runningButton?.id) {
            showsRunningButton = false
            guard client.runningButton != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            showsRunningButton = true
        }
        .onChange(of: buttons) { ClickboardShortcuts.buttonsDidChange() }
        .sheet(item: $editor) { editor in
            Group {
                switch editor {
                case .list:
                    ButtonList(buttons: $buttons)
                case .new(let button), .existing(let button):
                    NavigationStack {
                        ButtonForm(button: button, isNew: editor.isNew) { buttons.save($0) }
                    }
                }
            }
            // The page is disabled while the Mac is out of reach, but editing doesn't need the Mac.
            .environment(\.isEnabled, true)
        }
    }

    /// The names of the apps that have buttons but aren't in front.
    private var otherApps: [String] {
        buttons.groups.compactMap(\.app)
            .filter { $0.bundleID != client.status.frontApp?.bundleID }
            .map(\.name)
    }

    private func grid(_ buttons: [CustomButton]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
            ForEach(buttons) { button in
                CustomButtonTile(button: button) { client.press(button) }
                    // The Mac carries out the steps of one button at a time.
                    .disabled(client.runningButton != nil && button.steps.count > 1)
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editor = .existing(button) }
                    }
            }
        }
    }
}

/// Says which button the Mac is carrying out, and lets the user stop it.
private struct RunningButtonBar: View {
    let title: String
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Running “\(title)”")
                .font(.subheadline)
                .lineLimit(1)
            Spacer()
            Button("Stop", action: onStop)
                .buttonStyle(.glass)
        }
        .padding(12)
        .glassEffect(in: .rect(cornerRadius: 24))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

/// What the sheet edits.
private enum ButtonEditor: Identifiable {
    case list
    case new(CustomButton)
    case existing(CustomButton)

    var id: UUID? {
        switch self {
        case .list: nil
        case .new(let button), .existing(let button): button.id
        }
    }

    var isNew: Bool {
        if case .new = self { true } else { false }
    }
}

/// A button on the page, as large as the user's finger needs.
struct CustomButtonTile: View {
    let button: CustomButton
    let action: () -> Void

    @AppStorage(SettingsKey.haptics) private var haptics = true
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: button.symbol)
                    .font(.title2)
                    .frame(height: 28)
                Text(button.title.isEmpty ? "Name" : button.title)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(button.color.color.gradient, in: .rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(TileStyle())
        .sensoryFeedback(.impact(weight: .light), trigger: taps) { _, _ in haptics }
    }
}

private struct TileStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.4)
            .brightness(configuration.isPressed ? -0.1 : 0)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

extension CustomButton.Color {
    var color: SwiftUI.Color {
        switch self {
        case .gray: .gray
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        }
    }
}
