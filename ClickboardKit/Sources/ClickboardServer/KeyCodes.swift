#if os(macOS)
import Carbon.HIToolbox
import ClickboardKit
import CoreGraphics
import Foundation

/// Where a key is on the keyboard, and whether typing its character needs Shift.
struct KeyPosition: Equatable {
    var code: CGKeyCode
    var needsShift = false
}

/// Finds the keys that Clickboard's keys and characters are on.
enum KeyCodes {
    /// The position of each character on a keyboard layout.
    typealias Layout = [String: KeyPosition]

    /// The position of `key`, or `nil` if the keyboard doesn't have it.
    ///
    /// Shortcuts depend on the layout. The key that types "a" on a US keyboard types "q" on a
    /// French one, where Command-A sent by position would quit the app in front. Characters
    /// that `layout` lacks, as on a Greek keyboard, use the US position.
    static func position(for key: Key, on layout: Layout) -> KeyPosition? {
        if case .character(let character) = key, let position = layout[character.lowercased()] {
            return position
        }
        let code: Int? = switch key {
        case .returnKey: kVK_Return
        case .tab: kVK_Tab
        case .space: kVK_Space
        case .delete: kVK_Delete
        case .forwardDelete: kVK_ForwardDelete
        case .escape: kVK_Escape
        case .leftArrow: kVK_LeftArrow
        case .rightArrow: kVK_RightArrow
        case .upArrow: kVK_UpArrow
        case .downArrow: kVK_DownArrow
        case .home: kVK_Home
        case .end: kVK_End
        case .pageUp: kVK_PageUp
        case .pageDown: kVK_PageDown
        case .function(let number): functionKeys[number]
        case .character(let character): characterKeys[character.lowercased()]
        }
        return code.map { KeyPosition(code: CGKeyCode($0)) }
    }

    /// The layout the user types with now.
    @MainActor
    static func currentLayout() -> Layout {
        layout(of: TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue())
    }

    /// Asks the system which character each key types, alone and with Shift.
    @MainActor
    static func layout(of source: TISInputSource) -> Layout {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let keyboard = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return [:] }
            var layout: Layout = [:]
            for needsShift in [false, true] {
                // Codes 0x40 to 0x5C are the numeric keypad and volume keys. Leave them out, so
                // that digits and "+" use the main keys that apps expect in shortcuts.
                for code in UInt16(0)..<128 where !(0x40...0x5C).contains(code) {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var units = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        keyboard, code, UInt16(kUCKeyActionDown), needsShift ? UInt32(shiftKey >> 8) : 0,
                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                        &deadKeys, units.count, &length, &units
                    )
                    guard status == noErr, length > 0 else { continue }
                    let character = String(decoding: units.prefix(length), as: UTF16.self).lowercased()
                    if layout[character] == nil {
                        layout[character] = KeyPosition(code: code, needsShift: needsShift)
                    }
                }
            }
            return layout
        }
    }

    /// The event flags for a key and the modifiers held down with it.
    ///
    /// A keyboard marks some keys as if Fn were held down. macOS looks for that mark in its own
    /// shortcuts, such as Control-Up Arrow for Mission Control.
    static func flags(for key: Key, modifiers: Set<Modifier>) -> CGEventFlags {
        let flags = flags(for: modifiers)
        return switch key {
        case .leftArrow, .rightArrow, .upArrow, .downArrow: flags.union([.maskSecondaryFn, .maskNumericPad])
        case .home, .end, .pageUp, .pageDown, .forwardDelete, .function: flags.union(.maskSecondaryFn)
        default: flags
        }
    }

    /// The event flags for a set of modifiers.
    static func flags(for modifiers: Set<Modifier>) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    private static let functionKeys: [Int: Int] = [
        1: kVK_F1, 2: kVK_F2, 3: kVK_F3, 4: kVK_F4, 5: kVK_F5, 6: kVK_F6,
        7: kVK_F7, 8: kVK_F8, 9: kVK_F9, 10: kVK_F10, 11: kVK_F11, 12: kVK_F12,
    ]

    private static let characterKeys: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket,
        "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon,
        "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "`": kVK_ANSI_Grave,
    ]
}

/// Splits text into pieces that fit in a keyboard event, which carries at most 20 UTF-16 units.
enum TextChunks {
    /// The UTF-16 units of each piece. A character is never split, unless it is longer than a
    /// whole event.
    static func split(_ text: some StringProtocol, limit: Int = 20) -> [[UniChar]] {
        var chunks: [[UniChar]] = []
        var current: [UniChar] = []
        for character in text {
            let units = Array(character.utf16)
            if current.count + units.count > limit, !current.isEmpty {
                chunks.append(current)
                current = []
            }
            current += units
            while current.count > limit {
                chunks.append(Array(current.prefix(limit)))
                current.removeFirst(limit)
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
#endif
