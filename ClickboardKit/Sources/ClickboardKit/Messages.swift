import Communicate
import Foundation

/// Constants shared by the iPhone app and the Mac server.
public enum Clickboard {
    /// The Bonjour service type the server publishes: `_clickboard._tcp`.
    public static let serviceType: ServiceType = "clickboard"

    /// The number of digits in a pairing code.
    public static let pairingCodeLength = 6

    /// How many codes the user can try before they have to connect again. Both sides enforce it.
    public static let pairingAttempts = 3

    /// The largest message either side accepts, in bytes. Anyone on the network can connect to
    /// the Mac before pairing, so this keeps them from using up its memory.
    public static let maximumMessageSize = 4 << 20

    /// The URL scheme of the links in the server's QR code, such as
    /// `clickboard://connect?host=192.168.1.20&port=52100&name=Studio`.
    public static let urlScheme = "clickboard"
}

/// A message from the iPhone to the Mac.
///
/// Every message travels as one Communicate message whose content is the JSON encoding of this
/// type, such as `{"command":{"command":{"moveBy":{"dx":4,"dy":-2}}}}`.
public enum ClientMessage: Codable, Sendable, Hashable {
    /// Asks to be let in without a code, because the iPhone has paired with this Mac before. The
    /// Mac recognizes the iPhone by the identity it proved when it connected.
    case resume
    /// Asks the Mac to show a pairing code.
    case requestPairing
    /// Starts to check a code that the user typed. Holds the iPhone's `CodeExchange` share, which
    /// says nothing about the code.
    case pairingShare(value: Data)
    /// Proves that the user typed the right code, in reply to the Mac's share.
    case pairingProof(value: Data)
    /// Controls the Mac. The Mac closes the connection if the iPhone sends a command before it
    /// has been welcomed.
    case command(RemoteCommand)

    enum CommandCodingKeys: String, CodingKey {
        case _0 = "command"
    }
}

/// Something the iPhone asks the Mac to do.
public enum RemoteCommand: Codable, Sendable, Hashable {
    /// Moves the pointer by a number of points. Positive values move right and down.
    case moveBy(dx: Double, dy: Double)
    /// Presses, releases or clicks a mouse button where the pointer is.
    case mouse(button: MouseButton, action: MouseAction)
    /// Scrolls the content under the pointer by a number of points, as if a finger dragged
    /// it. Positive values move the content right and down, which shows what is to its left
    /// and above it.
    case scroll(dx: Double, dy: Double)
    /// Types text, which may include any Unicode characters. A line break presses Return.
    case type(text: String)
    /// Presses and releases a key while holding down the modifiers.
    case key(Key, modifiers: Set<Modifier> = [])
    /// Presses a media key.
    case media(MediaKey)
    /// Sets the output volume, from 0 to 1.
    case setVolume(Double)
    /// Brings a running app to the front.
    case activateApp(processID: Int32)
    /// Hides a running app.
    case hideApp(processID: Int32)
    /// Asks a running app to quit. The app may ask to save documents first.
    case quitApp(processID: Int32)
    /// Opens an installed app, or brings it to the front if it is running.
    case openApp(bundleID: String)
    /// Locks, sleeps, restarts or shuts down the Mac.
    case power(PowerAction)

    enum KeyCodingKeys: String, CodingKey {
        case _0 = "key"
        case modifiers
    }

    enum MediaCodingKeys: String, CodingKey {
        case _0 = "key"
    }

    enum SetVolumeCodingKeys: String, CodingKey {
        case _0 = "volume"
    }

    enum PowerCodingKeys: String, CodingKey {
        case _0 = "action"
    }
}

/// A message from the Mac to the iPhone.
public enum ServerMessage: Codable, Sendable, Hashable {
    /// The Mac is showing a pairing code and waiting for ``ClientMessage/pairingShare(value:)``.
    case pairingRequired
    /// The Mac's `CodeExchange` share, in reply to the iPhone's.
    case pairingShare(value: Data)
    /// The code was wrong. After the last attempt the Mac closes the connection.
    case pairingFailed(attemptsLeft: Int)
    /// The Mac isn't accepting new devices for now, because there have been too many wrong
    /// codes or too many devices are waiting. The Mac then closes the connection.
    case pairingUnavailable
    /// The code was right. The proof shows that the Mac knows the code too. The iPhone checks it
    /// and then remembers the Mac's identity.
    case paired(proof: Data)
    /// The iPhone may now send commands. Lists the apps it can open.
    case welcome(installedApps: [InstalledApp])
    /// The Mac's volume and running apps. Sent after ``welcome(installedApps:)`` and whenever
    /// they change.
    case status(ServerStatus)
    /// The icons of running apps. Each icon is sent once, after the first
    /// ``status(_:)`` that lists its app.
    case appIcons([AppIcon])
    /// A command could not be carried out. The message is written for the user.
    case commandFailed(message: String)

    enum StatusCodingKeys: String, CodingKey {
        case _0 = "status"
    }

    enum AppIconsCodingKeys: String, CodingKey {
        case _0 = "icons"
    }
}

/// A Mac running the Clickboard server.
public struct ServerInfo: Sendable, Hashable {
    /// The public key that the Mac proved to have when the iPhone connected.
    public var identity: PublicIdentity
    /// The Mac's name, such as "Studio".
    public var name: String

    public init(identity: PublicIdentity, name: String) {
        self.identity = identity
        self.name = name
    }
}

/// What the iPhone shows about the Mac's state.
public struct ServerStatus: Codable, Sendable, Hashable {
    /// The output volume from 0 to 1, or `nil` if the output device has no volume control.
    public var volume: Double?
    /// Whether the output is muted, or `nil` if the output device can't be muted.
    public var isMuted: Bool?
    /// The apps that appear in the Dock, in the order the system lists them.
    public var runningApps: [RunningApp]
    /// Whether the server has the Accessibility access it needs to move the pointer and type.
    public var canControlInput: Bool

    public init(volume: Double? = nil, isMuted: Bool? = nil, runningApps: [RunningApp] = [], canControlInput: Bool = true) {
        self.volume = volume
        self.isMuted = isMuted
        self.runningApps = runningApps
        self.canControlInput = canControlInput
    }
}

/// An app that is running on the Mac.
public struct RunningApp: Codable, Sendable, Hashable, Identifiable {
    public var processID: Int32
    public var bundleID: String?
    public var name: String
    /// Whether the app is in front.
    public var isActive: Bool
    public var isHidden: Bool

    public var id: Int32 { processID }

    public init(processID: Int32, bundleID: String?, name: String, isActive: Bool = false, isHidden: Bool = false) {
        self.processID = processID
        self.bundleID = bundleID
        self.name = name
        self.isActive = isActive
        self.isHidden = isHidden
    }
}

/// The icon of an app that is running on the Mac.
public struct AppIcon: Codable, Sendable, Hashable {
    public var processID: Int32
    /// The icon as PNG data, 64 pixels square.
    public var png: Data

    public init(processID: Int32, png: Data) {
        self.processID = processID
        self.png = png
    }
}

/// An app installed on the Mac.
public struct InstalledApp: Codable, Sendable, Hashable, Identifiable {
    public var bundleID: String
    public var name: String

    public var id: String { bundleID }

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum MouseButton: String, Codable, Sendable, Hashable, CaseIterable {
    case left, right, middle
}

public enum MouseAction: String, Codable, Sendable, Hashable {
    /// Holds the button down. The pointer then drags until ``release``.
    case press
    case release
    /// Presses and releases the button. Clicks that follow each other quickly count as a
    /// double or triple click.
    case click
}

/// A key that doesn't type a character, or a character key used in a shortcut.
public enum Key: Codable, Sendable, Hashable {
    case returnKey, tab, space, delete, forwardDelete, escape
    case leftArrow, rightArrow, upArrow, downArrow
    case home, end, pageUp, pageDown
    /// A function key from F1 to F12.
    case function(Int)
    /// A letter, digit or punctuation key, named by the character it types on a US keyboard,
    /// such as `"c"` in Command-C.
    case character(String)

    enum FunctionCodingKeys: String, CodingKey {
        case _0 = "number"
    }

    enum CharacterCodingKeys: String, CodingKey {
        case _0 = "character"
    }
}

public enum Modifier: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case control, option, shift, command

    public static func < (lhs: Modifier, rhs: Modifier) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// The symbol macOS shows in menus, such as ⌘.
    public var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }
}

public enum MediaKey: String, Codable, Sendable, Hashable {
    case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute
}

public enum PowerAction: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case lock, sleepDisplay, sleep, restart, shutDown

    public var id: Self { self }

    public var title: String {
        switch self {
        case .lock: "Lock Screen"
        case .sleepDisplay: "Turn Display Off"
        case .sleep: "Sleep"
        case .restart: "Restart"
        case .shutDown: "Shut Down"
        }
    }

    public var systemImage: String {
        switch self {
        case .lock: "lock"
        case .sleepDisplay: "display"
        case .sleep: "moon"
        case .restart: "arrow.clockwise"
        case .shutDown: "power"
        }
    }

    /// Whether the action closes apps, so the user should confirm it first.
    public var needsConfirmation: Bool {
        self == .restart || self == .shutDown
    }
}

extension Message {
    /// Wraps a Clickboard message in a Communicate message.
    public static func clickboard(_ value: some Encodable) throws -> Message {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try .json(value, encoder: encoder)
    }
}
