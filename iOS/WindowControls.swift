import ClickboardKit
import SwiftUI

/// Moves the window in front on the Mac.
struct WindowControls: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @State private var taps = 0

    private static let main: [WindowAction] = [.leftHalf, .rightHalf, .fill, .restore]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Self.main) { action in
                Button { send(action) } label: { icon(action.symbol) }
                    .accessibilityLabel(action.title)
            }
            Menu {
                ForEach(WindowAction.allCases.filter { !Self.main.contains($0) }) { action in
                    Button(action.title, systemImage: action.symbol) { send(action) }
                }
            } label: {
                icon("ellipsis")
            }
            .menuOrder(.fixed)
            .accessibilityLabel("More Window Positions")
        }
        .buttonStyle(.borderless)
        .tint(.primary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .glassEffect(in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Window")
        .sensoryFeedback(.impact(weight: .light), trigger: taps) { _, _ in haptics }
    }

    private func send(_ action: WindowAction) {
        taps += 1
        client.send(.window(action: action))
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title2)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
    }
}
