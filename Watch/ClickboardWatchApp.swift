import SwiftUI

@main
struct ClickboardWatchApp: App {
    @State private var phone = PhoneLink()

    var body: some Scene {
        WindowGroup {
            WatchRemoteView()
                .environment(phone)
        }
    }
}

/// Buttons for slides, music and whatever the user has made. A trial version, which also shows how long
/// each tap took.
struct WatchRemoteView: View {
    @Environment(PhoneLink.self) private var phone

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        slideButton("Back", symbol: "chevron.left", command: .previousSlide)
                            .frame(width: 56)
                        slideButton("Next", symbol: "chevron.right", command: .nextSlide)
                            .tint(.orange)
                            // Tapping two fingers together also goes to the next slide.
                            .handGestureShortcut(.primaryAction)
                    }
                    LastTap()
                    Button { phone.send(.playPause) } label: {
                        Label("Play or Pause", systemImage: "playpause.fill").frame(maxWidth: .infinity)
                    }
                    ForEach(phone.content.buttons) { button in
                        Button { phone.send(.button(id: button.id)) } label: {
                            Label(button.title, systemImage: button.symbol)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .tint(color(button.color))
                    }
                }
                .scenePadding(.horizontal)
            }
            .navigationTitle(phone.content.macName ?? "Clickboard")
        }
    }

    private func slideButton(_ title: String, symbol: String, command: WatchCommand) -> some View {
        Button { phone.send(command) } label: {
            Image(systemName: symbol)
                .font(.title2.bold())
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .accessibilityLabel(title)
    }

    private func color(_ name: String) -> Color {
        switch name {
        case "red": .red
        case "orange": .orange
        case "green": .green
        case "teal": .teal
        case "blue": .blue
        case "purple": .purple
        case "pink": .pink
        default: .gray
        }
    }
}

/// What became of the last tap.
private struct LastTap: View {
    @Environment(PhoneLink.self) private var phone

    var body: some View {
        Group {
            switch phone.result {
            case nil:
                Text(phone.content.macName == nil ? "Connect to your Mac on your iPhone first." : " ")
            case .waiting:
                ProgressView().controlSize(.small)
            case .done(let seconds, let reply):
                VStack {
                    Text(format(seconds)).foregroundStyle(.green)
                    Text([reply.connecting.map { "\(format($0)) to connect" }, reply.wasLocked ? "locked" : nil]
                        .compactMap(\.self).joined(separator: ", "))
                }
            case .failed(let message):
                Text(message).foregroundStyle(.red)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 36)
    }

    private func format(_ seconds: Double) -> String {
        "\(seconds.formatted(.number.precision(.fractionLength(2)))) s"
    }
}
