import ClickboardKit
import SwiftUI

/// Keys for the values the app keeps with `@AppStorage`.
enum SettingsKey {
    static let trackpadSpeed = "trackpadSpeed"
    static let scrollSpeed = "scrollSpeed"
    static let naturalScrolling = "naturalScrolling"
    static let clicksWhereTapped = "clicksWhereTapped"
    static let airMouseSensitivity = "airMouseSensitivity"
    /// Points per radian. Turning the iPhone about 40° crosses a MacBook's screen.
    static let defaultAirMouseSensitivity = 2000.0
    static let airMouseMode = "airMouseMode"
    static let tableSensitivity = "tableSensitivity"
    /// Points per metre. Sliding the iPhone about 12 cm crosses a MacBook's screen.
    static let defaultTableSensitivity = 12_000.0
    static let haptics = "haptics"
    static let presentationTimer = "presentationTimer"
    static let background = "background"
}

/// A picture behind the remote's pages. The pictures come from the first version of the app.
enum Background: String, CaseIterable, Identifiable {
    case none, nebula, flowers, metal

    var id: Self { self }

    var title: String {
        switch self {
        case .none: "None"
        case .nebula: "Nebula"
        case .flowers: "Flowers"
        case .metal: "Metal"
        }
    }

    /// The appearance that keeps text readable. All the pictures are dark.
    var colorScheme: ColorScheme? {
        self == .none ? nil : .dark
    }

    @ViewBuilder
    var view: some View {
        switch self {
        case .none:
            Color(.systemGroupedBackground).ignoresSafeArea()
        case .nebula, .flowers, .metal:
            Image(decorative: "Background" + title)
                .resizable()
                .scaledToFill()
                .ignoresSafeArea()
                .overlay(.black.opacity(0.2))
        }
    }
}

struct SettingsView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.trackpadSpeed) private var trackpadSpeed = 1.5
    @AppStorage(SettingsKey.scrollSpeed) private var scrollSpeed = 1.0
    @AppStorage(SettingsKey.naturalScrolling) private var naturalScrolling = true
    @AppStorage(SettingsKey.clicksWhereTapped) private var clicksWhereTapped = true
    @AppStorage(SettingsKey.airMouseSensitivity) private var airMouseSensitivity = SettingsKey.defaultAirMouseSensitivity
    @AppStorage(SettingsKey.tableSensitivity) private var tableSensitivity = SettingsKey.defaultTableSensitivity
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @AppStorage(SettingsKey.background) private var background = Background.none
    @State private var isConfirmingForget = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Trackpad") {
                    LabeledContent("Pointer Speed") {
                        Slider(value: $trackpadSpeed, in: 0.5...4)
                    }
                    LabeledContent("Scroll Speed") {
                        Slider(value: $scrollSpeed, in: 0.25...3)
                    }
                    Toggle("Natural Scrolling", isOn: $naturalScrolling)
                }
                Section("Mac’s Screen") {
                    Toggle("Click Where You Tap", isOn: $clicksWhereTapped)
                }
                if UIDevice.current.userInterfaceIdiom == .phone {
                    airMouse
                }
                Section("Appearance") {
                    Picker("Background", selection: $background) {
                        ForEach(Background.allCases) { background in
                            Text(background.title).tag(background)
                        }
                    }
                    Toggle("Haptic Feedback", isOn: $haptics)
                }
                if let details = client.macDetails {
                    MacDetailsSection(name: client.state.name ?? "Mac", details: details)
                }
                if let mac = client.state.mac {
                    Section {
                        Button("Forget \(mac.name)", role: .destructive) {
                            isConfirmingForget = true
                        }
                        .confirmationDialog("Forget \(mac.name)?", isPresented: $isConfirmingForget, titleVisibility: .visible) {
                            Button("Forget", role: .destructive) {
                                client.forget(mac)
                                dismiss()
                            }
                        } message: {
                            Text("You’ll need to enter a new pairing code to connect again.")
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) { dismiss() }
                }
            }
        }
    }

    private var airMouse: some View {
        Section {
            LabeledContent("Pointing") {
                Slider(value: $airMouseSensitivity, in: 500...5000)
            }
            LabeledContent("On a Table") {
                Slider(value: $tableSensitivity, in: 4000...30_000)
            }
        } header: {
            Text("Air Mouse")
        } footer: {
            Text("How far the pointer moves when you turn or slide your iPhone.")
        }
    }
}
