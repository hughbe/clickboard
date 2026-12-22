import ClickboardKit
import SwiftUI
import UIKit

/// A field that shows the on-screen keyboard and reports every key as it is pressed, also on an attached
/// keyboard.
///
/// A `TextField` reports its whole text after it changes, so quick key presses can be merged,
/// and pressing Delete in an empty field reports nothing. A remote keyboard needs each press.
struct KeyInputField: UIViewRepresentable {
    enum Input {
        /// Characters to type. Pasting or dictating can insert several at once.
        case text(String)
        case returnKey
        case delete
        /// A key that doesn't type text, or a shortcut, on an attached keyboard.
        case key(Key, Set<Modifier>)
    }

    @Binding var isFocused: Bool
    let onInput: (Input) -> Void

    func makeUIView(context: Context) -> InputView {
        let view = InputView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: InputView, context: Context) {
        view.onInput = onInput
        view.onFocusChange = { isFocused = $0 }
    }

    class InputView: UIView, UIKeyInput {
        var onInput: ((Input) -> Void)?
        var onFocusChange: ((Bool) -> Void)?

        // The Mac holds the text, so there is always something that Delete might remove.
        var hasText: Bool { true }

        // Changes the keyboard makes by itself would not match what the user typed.
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

        override init(frame: CGRect) {
            super.init(frame: frame)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleFocus)))
            isAccessibilityElement = true
            accessibilityLabel = "Type on the Mac"
            accessibilityHint = "Shows or hides the keyboard"
            accessibilityTraits = .button
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var canBecomeFirstResponder: Bool { true }

        override func becomeFirstResponder() -> Bool {
            let changed = super.becomeFirstResponder()
            if changed { onFocusChange?(true) }
            return changed
        }

        override func resignFirstResponder() -> Bool {
            stopRepeating()
            send(queue.empty())
            let changed = super.resignFirstResponder()
            if changed { onFocusChange?(false) }
            return changed
        }

        func insertText(_ text: String) {
            onInput?(text == "\n" ? .returnKey : .text(text))
            send(queue.received())
        }

        func deleteBackward() {
            onInput?(.delete)
            send(queue.received())
        }

        @objc private func toggleFocus() {
            _ = isFirstResponder ? resignFirstResponder() : becomeFirstResponder()
        }

        // MARK: Attached keyboard

        /// The system reports text a moment after its press, so shortcuts would overtake it.
        private var queue = PressedKeyQueue()
        private var emptying: Task<Void, Never>?

        /// The press that repeats while its key is held down.
        private var repeating: (press: UIPress, task: Task<Void, Never>)?

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            stopRepeating()
            let others = presses.filter { !handle($0) }
            // The system turns the other presses into text.
            if !others.isEmpty { super.pressesBegan(others, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let repeating, presses.contains(repeating.press) { stopRepeating() }
            super.pressesEnded(presses, with: event)
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            stopRepeating()
            super.pressesCancelled(presses, with: event)
        }

        /// Reports a press if it is a key for the Mac. Returns `false` if the system reports it.
        private func handle(_ press: UIPress) -> Bool {
            guard let uiKey = press.key else { return false }
            // Some presses type nothing, such as an accent before its letter. Don't wait long for them.
            emptying?.cancel()
            emptying = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                send(queue.empty())
            }
            let modifiers = Set(uiKey.modifierFlags)
            guard let key = HardwareKey.key(
                usage: uiKey.keyCode.rawValue, characters: uiKey.charactersIgnoringModifiers, modifiers: modifiers
            ) else {
                // Command and the other modifiers have no characters.
                if !uiKey.characters.isEmpty { queue.typed() }
                return false
            }
            send(queue.key(key, modifiers))
            if HardwareKey.repeats(key, modifiers: modifiers) {
                let task = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    // The system may not say that a key was let go after the user has left the app.
                    while !Task.isCancelled, let self, window?.windowScene?.activationState == .foregroundActive {
                        onInput?(.key(key, modifiers))
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                repeating = (press, task)
            }
            return true
        }

        private func send(_ keys: [PressedKey]) {
            for press in keys { onInput?(.key(press.key, press.modifiers)) }
        }

        private func stopRepeating() {
            repeating?.task.cancel()
            repeating = nil
        }
    }
}

private extension Set<Modifier> {
    init(_ flags: UIKeyModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.alternate) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }
}

extension View {
    /// Sends what the user types on an attached keyboard to the Mac while this view is in front, without a
    /// field that has to be tapped first.
    func sendsAttachedKeyboard() -> some View {
        modifier(AttachedKeyboard())
    }
}

private struct AttachedKeyboard: ViewModifier {
    @Environment(RemoteClient.self) private var client

    func body(content: Content) -> some View {
        content.background {
            KeyCatcher { client.type($0) }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

extension RemoteClient {
    /// Types or presses on the Mac what the user typed or pressed here.
    func type(_ input: KeyInputField.Input) {
        switch input {
        case .text(let text): send(.type(text: text))
        case .returnKey: send(.key(.returnKey))
        case .delete: send(.key(.delete))
        case .key(let key, let modifiers): send(.key(key, modifiers: modifiers))
        }
    }
}

/// An invisible view that receives what is typed on an attached keyboard when nothing else wants it. It
/// does nothing without one, because it never shows the on-screen keyboard.
private struct KeyCatcher: UIViewRepresentable {
    let onInput: (KeyInputField.Input) -> Void

    func makeUIView(context: Context) -> CatcherView { CatcherView() }
    func updateUIView(_ view: CatcherView, context: Context) { view.onInput = onInput }

    final class CatcherView: KeyInputField.InputView {
        private var watching: Task<Void, Never>?
        private let noKeyboard = UIView()

        /// Replaces the on-screen keyboard with nothing.
        override var inputView: UIView? { noKeyboard }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            // The bar with suggestions would otherwise show at the bottom.
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watching?.cancel()
            guard window != nil else { return }
            // Many things take the keyboard and give it back, such as search fields, sheets and menus.
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    self?.update()
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }

        /// Takes the keyboard if nothing else has it, and lets go of it if something covers this view.
        private func update() {
            guard isInFront, !UIAccessibility.isVoiceOverRunning else {
                if isFirstResponder { _ = resignFirstResponder() }
                return
            }
            if !isFirstResponder, !(UIResponder.first is UIKeyInput) { _ = becomeFirstResponder() }
        }

        /// Whether no sheet or menu covers this view.
        private var isInFront: Bool {
            guard let window, window.isKeyWindow, var top = window.rootViewController else { return false }
            while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
            return isDescendant(of: top.view)
        }
    }
}

private extension UIResponder {
    private static weak var found: UIResponder?

    /// What receives the keyboard now. This is the window or the app if nothing asked for it.
    static var first: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(reportAsFirst), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func reportAsFirst() { UIResponder.found = self }
}
