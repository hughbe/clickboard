import SwiftUI
import UIKit

/// A field that shows the iPhone's keyboard and reports every key as it is pressed.
///
/// A `TextField` reports its whole text after it changes, so quick key presses can be merged,
/// and pressing Delete in an empty field reports nothing. A remote keyboard needs each press.
struct KeyInputField: UIViewRepresentable {
    enum Input {
        /// Characters to type. Pasting or dictating can insert several at once.
        case text(String)
        case returnKey
        case delete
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

    final class InputView: UIView, UIKeyInput {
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
            let changed = super.resignFirstResponder()
            if changed { onFocusChange?(false) }
            return changed
        }

        func insertText(_ text: String) {
            onInput?(text == "\n" ? .returnKey : .text(text))
        }

        func deleteBackward() {
            onInput?(.delete)
        }

        @objc private func toggleFocus() {
            _ = isFirstResponder ? resignFirstResponder() : becomeFirstResponder()
        }
    }
}
