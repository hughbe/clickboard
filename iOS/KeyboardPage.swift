import ClickboardKit
import SwiftUI

/// Types on the Mac with the iPhone's keyboard, and presses keys the iPhone's keyboard lacks.
struct KeyboardPage: View {
    @Environment(RemoteClient.self) private var client
    /// The last characters typed since the most recent Return, to show what was sent.
    @State private var recentText = ""
    @State private var modifiers: Set<Modifier> = []
    @State private var isTyping = false
    @State private var isShowingClipboard = false
    @State private var isSendingFiles = false

    private struct Shortcut: Identifiable {
        var title: String
        var systemImage: String
        var key: Key
        var modifiers: Set<Modifier>
        var id: String { title }
    }

    private static let shortcuts = [
        Shortcut(title: "Copy", systemImage: "doc.on.doc", key: .character("c"), modifiers: [.command]),
        Shortcut(title: "Paste", systemImage: "doc.on.clipboard", key: .character("v"), modifiers: [.command]),
        Shortcut(title: "Undo", systemImage: "arrow.uturn.backward", key: .character("z"), modifiers: [.command]),
        Shortcut(title: "Spotlight", systemImage: "magnifyingglass", key: .space, modifiers: [.command]),
        Shortcut(title: "Next App", systemImage: "rectangle.2.swap", key: .tab, modifiers: [.command]),
        Shortcut(title: "Close", systemImage: "xmark.square", key: .character("w"), modifiers: [.command]),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                KeyInputField(isFocused: $isTyping, onInput: handle)
                    .overlay(alignment: .leading) {
                        Text(recentText.isEmpty ? (isTyping ? "Type on your Mac" : "Tap to type") : recentText)
                            .foregroundStyle(recentText.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .padding(.horizontal, 20)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .frame(height: 54)
                    .glassEffect(.regular.tint(isTyping ? .accentColor.opacity(0.15) : nil), in: .capsule)

                HStack(spacing: 8) {
                    ForEach(Modifier.allCases, id: \.self) { modifier in
                        Toggle(modifier.symbol, isOn: Binding(
                            get: { modifiers.contains(modifier) },
                            set: { isOn in
                                if isOn { modifiers.insert(modifier) } else { modifiers.remove(modifier) }
                            }
                        ))
                        .toggleStyle(.button)
                        .buttonStyle(.glass)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(modifier.rawValue.capitalized)
                    }
                }

                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        key("esc", .escape)
                        key("tab", .tab)
                        key("Up", systemImage: "arrow.up", .upArrow)
                        key("Delete", systemImage: "delete.left", .delete)
                    }
                    GridRow {
                        key("space", .space)
                        key("Left", systemImage: "arrow.left", .leftArrow)
                        key("Down", systemImage: "arrow.down", .downArrow)
                        key("Right", systemImage: "arrow.right", .rightArrow)
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108))], spacing: 8) {
                    ForEach(Self.shortcuts) { shortcut in
                        Button {
                            client.send(.key(shortcut.key, modifiers: shortcut.modifiers))
                        } label: {
                            Label(shortcut.title, systemImage: shortcut.systemImage)
                                .labelStyle(.titleAndIcon)
                                .font(.footnote)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.glass)
                    }
                }

                HStack(spacing: 8) {
                    Button("Shared Clipboard", systemImage: "list.clipboard") {
                        isShowingClipboard = true
                    }
                    Button("Send Files", systemImage: "arrow.up.doc") {
                        isSendingFiles = true
                    }
                }
                .buttonStyle(.glass)

                HStack(spacing: 8) {
                    Menu("Function Keys", systemImage: "fn") {
                        ForEach(1...12, id: \.self) { number in
                            Button("F\(number)") { press(.function(number)) }
                        }
                    }
                }
                .buttonStyle(.glass)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $isShowingClipboard) {
            ClipboardView()
        }
        .sheet(isPresented: $isSendingFiles) {
            SendFilesView()
        }
    }

    private func key(_ title: String, systemImage: String? = nil, _ key: Key) -> some View {
        Button {
            press(key)
        } label: {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                } else {
                    Text(title)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(title)
    }

    /// Presses a key with the selected modifiers, then clears them.
    private func press(_ key: Key) {
        client.send(.key(key, modifiers: modifiers))
        modifiers = []
    }

    private func handle(_ input: KeyInputField.Input) {
        // The keyboard can stay open while the phone connects to the Mac again. Don't show text as
        // typed when it isn't sent.
        guard client.isConnected else { return }
        switch input {
        case .returnKey:
            press(.returnKey)
            recentText = ""
        case .delete:
            press(.delete)
            recentText = String(recentText.dropLast())
        case .key(let key, let held):
            // The modifiers on screen work together with the ones on the attached keyboard.
            modifiers.formUnion(held)
            press(key)
            recentText = ""
        case .text(let text) where modifiers.isEmpty:
            client.send(.type(text: text))
            recentText = String((recentText + text).suffix(60))
        case .text(let text):
            // With a modifier selected, the characters are a shortcut such as Command-C.
            let held = modifiers
            for character in text {
                client.send(.key(.character(String(character)), modifiers: held))
            }
            modifiers = []
        }
    }
}
