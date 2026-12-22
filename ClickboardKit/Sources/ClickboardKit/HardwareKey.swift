import Foundation

/// Decides what to do with a press on a keyboard that is attached to the iPhone or iPad.
public enum HardwareKey {
    /// The key to press on the Mac, or `nil` if the press types text, starts a new line or deletes. The
    /// system reports those itself, which takes care of accents and of alphabets that need several presses.
    ///
    /// - Parameters:
    ///   - usage: The key's number in the USB standard for keyboards, as `UIKey.keyCode` gives it.
    ///   - characters: What the key types without modifiers.
    ///   - modifiers: The modifiers that are held down.
    public static func key(usage: Int, characters: String, modifiers: Set<Modifier>) -> Key? {
        if let key = specialKeys[usage] {
            // The system reports these two like text, and repeats them.
            return modifiers.isEmpty && (key == .returnKey || key == .delete) ? nil : key
        }
        // Shift and Option also type characters, such as "A" and "é", but the others never do.
        guard !modifiers.isDisjoint(with: [.command, .control]) else { return nil }
        if usage == 0x2C { return .space }
        // A key such as Command itself has no characters, and some have a long name instead.
        guard characters.count == 1, let scalar = characters.unicodeScalars.first,
              !scalar.properties.isWhitespace, scalar.properties.generalCategory != .control
        else { return nil }
        return .character(characters.lowercased())
    }

    /// Whether holding the key down presses it again and again. Shortcuts with Command don't repeat,
    /// because closing or deleting many things by accident is worse than pressing twice.
    public static func repeats(_ key: Key, modifiers: Set<Modifier>) -> Bool {
        guard !modifiers.contains(.command) else { return false }
        return switch key {
        case .leftArrow, .rightArrow, .upArrow, .downArrow, .delete, .forwardDelete, .pageUp, .pageDown: true
        default: false
        }
    }

    private static let specialKeys: [Int: Key] = {
        var keys: [Int: Key] = [
            0x28: .returnKey, 0x58: .returnKey, 0x29: .escape, 0x2A: .delete, 0x2B: .tab, 0x4C: .forwardDelete,
            0x4F: .rightArrow, 0x50: .leftArrow, 0x51: .downArrow, 0x52: .upArrow,
            0x4A: .home, 0x4D: .end, 0x4B: .pageUp, 0x4E: .pageDown,
        ]
        for number in 1...12 { keys[0x39 + number] = .function(number) }
        return keys
    }()
}

/// A key and the modifiers held down with it.
public struct PressedKey: Sendable, Hashable {
    public var key: Key
    public var modifiers: Set<Modifier>

    public init(_ key: Key, _ modifiers: Set<Modifier>) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// Keeps keys behind text that was typed before them but that the system hasn't reported yet.
public struct PressedKeyQueue: Sendable {
    /// The presses still to report, in order. `nil` stands for one that the system will report.
    private var presses: [PressedKey?] = []

    public init() {}

    /// Notes a press that the system will report as text.
    public mutating func typed() {
        presses.append(nil)
    }

    /// Adds a key, and returns the keys to send now.
    public mutating func key(_ key: Key, _ modifiers: Set<Modifier>) -> [PressedKey] {
        presses.append(PressedKey(key, modifiers))
        return next()
    }

    /// Notes that the system reported a press, and returns the keys that waited for it.
    public mutating func received() -> [PressedKey] {
        if let first = presses.first, first == nil { presses.removeFirst() }
        return next()
    }

    /// Stops waiting, and returns every key that is left.
    public mutating func empty() -> [PressedKey] {
        defer { presses = [] }
        return presses.compactMap(\.self)
    }

    private mutating func next() -> [PressedKey] {
        let ready = presses.prefix { $0 != nil }.compactMap(\.self)
        presses.removeFirst(ready.count)
        return ready
    }
}
