import Foundation

/// A button that the user made, which does one or more things on the Mac.
public struct CustomButton: Codable, Sendable, Hashable, Identifiable {
    /// One of the things that a button does.
    public enum Step: Codable, Sendable, Hashable {
        case shortcut(key: Key, modifiers: Set<Modifier>)
        case media(key: MediaKey)
        /// Opens an app. The next step starts when the app is in front. The name is for showing to the
        /// user.
        case openApp(bundleID: String, name: String)
        case type(text: String, pressesReturn: Bool)
        /// Moves or resizes the front window.
        case window(action: WindowAction)
        /// Does nothing for a while, for an app that isn't ready for the next step at once.
        case wait(seconds: Double)

        /// How long a step can wait, in seconds.
        public static let waitingTimes = 0.5...10.0
    }

    public enum Color: String, Codable, Sendable, Hashable, CaseIterable {
        case gray, red, orange, green, teal, blue, purple, pink
    }

    public var id: UUID
    public var title: String
    /// The name of an SF Symbol.
    public var symbol: String
    public var color: Color
    /// What the button does, in order.
    public var steps: [Step]
    /// The app that must be in front for the button to show, or `nil` if it always shows.
    public var onlyIn: InstalledApp?

    public init(
        id: UUID = UUID(), title: String, symbol: String = "star", color: Color = .blue, steps: [Step],
        onlyIn: InstalledApp? = nil
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.color = color
        self.steps = steps
        self.onlyIn = onlyIn
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, symbol, color, steps, onlyIn
    }

    private enum EarlierCodingKeys: String, CodingKey {
        case action
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        symbol = try container.decode(String.self, forKey: .symbol)
        color = try container.decode(Color.self, forKey: .color)
        onlyIn = try container.decodeIfPresent(InstalledApp.self, forKey: .onlyIn)
        if container.contains(.steps) {
            steps = try container.decode([Step].self, forKey: .steps)
        } else {
            // Buttons used to do one thing each, and were saved with that.
            steps = [try decoder.container(keyedBy: EarlierCodingKeys.self).decode(Step.self, forKey: .action)]
        }
    }

    /// Whether the button has a title, and its steps do something.
    public var isComplete: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && steps.allSatisfy(\.isComplete)
            && steps.contains { $0.command != nil }
    }

    /// A few words about what the button does, such as "⇧⌘5".
    public var summary: String {
        guard let first = steps.first else { return "" }
        return switch steps.count {
        case 1: first.summary
        case 2: "\(first.summary), then 1 more step"
        default: "\(first.summary), then \(steps.count - 1) more steps"
        }
    }

    /// Buttons to start from.
    public static var suggestions: [CustomButton] {
        [
            CustomButton(title: "Screenshot", symbol: "camera.viewfinder", color: .teal, steps: [.shortcut(key: .character("5"), modifiers: [.shift, .command])]),
            CustomButton(title: "Mission Control", symbol: "rectangle.3.group", color: .purple, steps: [.shortcut(key: .upArrow, modifiers: [.control])]),
            CustomButton(title: "Full Screen", symbol: "arrow.up.left.and.arrow.down.right", color: .green, steps: [.shortcut(key: .character("f"), modifiers: [.control, .command])]),
            CustomButton(title: "Reopen Tab", symbol: "arrow.uturn.backward", color: .orange, steps: [.shortcut(key: .character("t"), modifiers: [.shift, .command])]),
            CustomButton(
                title: "New Note", symbol: "pencil", color: .orange,
                steps: [.openApp(bundleID: "com.apple.Notes", name: "Notes"), .shortcut(key: .character("n"), modifiers: [.command])]
            ),
            CustomButton(
                title: "Private Window", symbol: "globe", color: .blue,
                steps: [.openApp(bundleID: "com.apple.Safari", name: "Safari"), .shortcut(key: .character("n"), modifiers: [.shift, .command])]
            ),
            CustomButton(
                title: "Mute in Zoom", symbol: "mic.slash", color: .red, steps: [.shortcut(key: .character("a"), modifiers: [.shift, .command])],
                onlyIn: InstalledApp(bundleID: "us.zoom.xos", name: "Zoom")
            ),
            CustomButton(
                title: "Mute in Teams", symbol: "mic.slash", color: .red, steps: [.shortcut(key: .character("m"), modifiers: [.shift, .command])],
                onlyIn: InstalledApp(bundleID: "com.microsoft.teams2", name: "Microsoft Teams")
            ),
            CustomButton(title: "Mute in Google Meet", symbol: "mic.slash", color: .red, steps: [.shortcut(key: .character("d"), modifiers: [.command])]),
        ]
    }

    /// The symbols that a button can have.
    public static let symbols = [
        "star", "heart", "bolt", "flag", "bell", "bookmark",
        "mic.slash", "mic", "video", "video.slash", "phone.down", "speaker.slash",
        "camera", "camera.viewfinder", "photo", "music.note", "film", "gamecontroller",
        "globe", "envelope", "message", "calendar", "doc", "folder",
        "rectangle.lefthalf.filled", "rectangle.righthalf.filled", "rectangle.tophalf.filled", "rectangle.bottomhalf.filled", "rectangle.inset.filled", "display.2",
        "playpause", "forward", "backward", "speaker.wave.2", "play.rectangle", "desktopcomputer",
        "keyboard", "terminal", "hammer", "paintbrush", "pencil", "scissors",
        "magnifyingglass", "rectangle.3.group", "arrow.up.left.and.arrow.down.right", "arrow.uturn.backward", "arrow.clockwise", "lock",
    ]
}

extension CustomButton.Step {
    /// What to ask the Mac to do, or `nil` if the step only waits.
    public var command: RemoteCommand? {
        switch self {
        case .shortcut(let key, let modifiers): .key(key, modifiers: modifiers)
        case .media(let key): .media(key)
        case .openApp(let bundleID, _): .openApp(bundleID: bundleID)
        case .type(let text, let pressesReturn): .type(text: pressesReturn ? text + "\n" : text)
        case .window(let action): .window(action: action)
        case .wait: nil
        }
    }

    /// Whether the user has chosen everything that the step needs.
    public var isComplete: Bool {
        switch self {
        case .shortcut, .media, .window, .wait: true
        case .openApp(let bundleID, _): !bundleID.isEmpty
        case .type(let text, _): !text.isEmpty
        }
    }

    /// A few words about what the step does, such as "⇧⌘5".
    public var summary: String {
        switch self {
        case .shortcut(let key, let modifiers): modifiers.sorted().map(\.symbol).joined() + key.title
        case .media(let key): key.title
        case .openApp(_, let name): "Opens \(name)"
        case .type(let text, _): "Types “\(text.prefix(40))”"
        case .window(let action): action.summary
        case .wait(let seconds): "Waits \(seconds.formatted()) \(seconds == 1 ? "second" : "seconds")"
        }
    }
}

/// The user's buttons, in order. Save ``rawValue`` to keep them.
public struct CustomButtons: Sendable, Hashable, RawRepresentable {
    public var all: [CustomButton]

    public init(_ all: [CustomButton] = []) {
        self.all = all
    }

    // Without these, Swift compares the raw values, which list a shortcut's modifiers in any order.
    public static func == (lhs: CustomButtons, rhs: CustomButtons) -> Bool { lhs.all == rhs.all }
    public func hash(into hasher: inout Hasher) { hasher.combine(all) }

    /// Changes the button with the same ID, or adds the button to the end.
    public mutating func save(_ button: CustomButton) {
        if let index = all.firstIndex(where: { $0.id == button.id }) {
            all[index] = button
        } else {
            all.append(button)
        }
    }

    /// Adds buttons from a backup. One that the user still has changes back to how it was.
    public mutating func restore(_ backup: ButtonBackup) {
        for button in backup.buttons { save(button) }
    }

    /// Buttons that show at the same time.
    public struct Group: Sendable, Hashable, Identifiable {
        /// The app that must be in front, or `nil` for the buttons that always show.
        public var app: InstalledApp?
        public var buttons: [CustomButton]

        public var id: String { app?.bundleID ?? "" }
    }

    /// The buttons that always show, then those for each app in order of its name. No group is empty.
    public var groups: [Group] {
        Dictionary(grouping: all) { $0.onlyIn?.bundleID }
            .values
            .map { Group(app: $0[0].onlyIn, buttons: $0) }
            .sorted { lhs, rhs in
                guard let left = lhs.app else { return true }
                guard let right = rhs.app else { return false }
                let order = left.name.localizedStandardCompare(right.name)
                return order == .orderedSame ? left.bundleID < right.bundleID : order == .orderedAscending
            }
    }

    /// Replaces the buttons of `group` with the ones it has now, in their new order.
    public mutating func update(_ group: Group) {
        // The order only matters within a group, so the group can move to the end.
        all.removeAll { $0.onlyIn?.bundleID == group.app?.bundleID }
        all += group.buttons
    }

    public var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(all)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    public init?(rawValue: String) {
        guard let all = try? JSONDecoder().decode([CustomButton].self, from: Data(rawValue.utf8)) else { return nil }
        self.all = all
    }
}

extension Key {
    /// Keys that belong together in a list.
    public struct Group: Identifiable, Sendable {
        public var title: String
        public var keys: [Key]
        public var id: String { title }
    }

    /// Every key that can be used in a shortcut.
    public static let groups = [
        Group(title: "Letters", keys: "abcdefghijklmnopqrstuvwxyz".map { .character(String($0)) }),
        Group(title: "Digits", keys: "0123456789".map { .character(String($0)) }),
        Group(title: "Punctuation", keys: "-=[]\\;',./`".map { .character(String($0)) }),
        Group(title: "Arrows and Pages", keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown]),
        Group(title: "Other Keys", keys: [.returnKey, .space, .tab, .escape, .delete, .forwardDelete]),
        Group(title: "Function Keys", keys: (1...12).map { .function($0) }),
    ]

    /// What the key is called, such as "Return", "A" or "F5".
    public var title: String {
        switch self {
        case .returnKey: "Return"
        case .tab: "Tab"
        case .space: "Space"
        case .delete: "Delete"
        case .forwardDelete: "Forward Delete"
        case .escape: "Escape"
        case .leftArrow: "←"
        case .rightArrow: "→"
        case .upArrow: "↑"
        case .downArrow: "↓"
        case .home: "Home"
        case .end: "End"
        case .pageUp: "Page Up"
        case .pageDown: "Page Down"
        case .function(let number): "F\(number)"
        case .character(let character): character.uppercased()
        }
    }

    /// What VoiceOver says for the key.
    public var spokenTitle: String {
        switch self {
        case .leftArrow: "Left Arrow"
        case .rightArrow: "Right Arrow"
        case .upArrow: "Up Arrow"
        case .downArrow: "Down Arrow"
        default: title
        }
    }
}
