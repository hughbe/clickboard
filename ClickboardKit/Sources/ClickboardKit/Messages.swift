import Communicate
import Foundation

/// Constants shared by the iPhone app and the Mac server.
public enum Clickboard {
    /// The Bonjour service type the server publishes: `_clickboard._tcp`.
    public static let serviceType: ServiceType = "clickboard"

    /// The largest message either side accepts, in bytes. Anyone on the network can connect to
    /// the Mac before pairing, so this keeps them from using up its memory.
    public static let maximumMessageSize = 4 << 20

    /// The URL scheme of the links in the server's QR code, such as
    /// `clickboard://connect?host=192.168.1.20&port=52100&name=Studio`.
    public static let urlScheme = "clickboard"
}

/// Something the iPhone asks the Mac to do.
///
/// Every command travels as one Communicate message whose content is the JSON encoding of this
/// type, such as `{"moveBy":{"dx":4,"dy":-2}}`. The iPhone sends commands only to a Mac that it has
/// paired with.
public enum RemoteCommand: Codable, Sendable, Hashable {
    /// Says what the connection is for. This is the first command on every connection.
    case begin(purpose: ConnectionPurpose)
    /// Tells the Mac about the iPhone. Sent when the Mac welcomes the iPhone, and whenever it changes.
    case device(details: DeviceDetails)
    /// Moves the pointer by a number of points. Positive values move right and down.
    case moveBy(dx: Double, dy: Double)
    /// Puts the pointer on a point of a display. `x` and `y` go from 0 to 1, starting at the top left.
    case moveTo(display: UInt32, x: Double, y: Double)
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
    /// Moves or resizes the front window.
    case window(action: WindowAction)
    /// Carries out the steps of a button in order. The Mac answers with
    /// ``ServerMessage/finished(id:failure:)`` and the same number, and stops early if the phone
    /// disconnects. Nothing happens if `onlyIn` names an app that isn't in front.
    case run(steps: [CustomButton.Step], onlyIn: InstalledApp? = nil, id: Int)
    /// Stops carrying out steps. The Mac doesn't answer.
    case stop(id: Int)
    /// Locks, sleeps, restarts or shuts down the Mac.
    case power(PowerAction)
    /// Puts an item on the Mac's clipboard. The Mac answers with ``ServerMessage/clipboard(_:id:)``
    /// and the same number.
    case setClipboard(item: ClipboardItem, id: Int)
    /// Asks for the item on the Mac's clipboard. The Mac answers in the same way.
    case getClipboard(id: Int)
    /// Announces a file to save on the Mac. Its bytes follow in messages of the type `public.data`.
    /// The Mac answers with ``ServerMessage/fileReceived(id:failure:)`` and the same number, once it
    /// has the whole file or can't save it.
    case startFile(name: String, size: Int, id: Int)
    /// Asks for a file that the Mac has offered with ``ServerMessage/fileOffered(_:)``. Its bytes follow in
    /// messages of the type `public.data`, and then the Mac answers with
    /// ``ServerMessage/finished(id:failure:)`` and the same number.
    case getFile(file: UUID, id: Int)
    /// Says that the phone has saved a file from the Mac, or why it couldn't. The failure is written for
    /// the user.
    case fileSaved(file: UUID, failure: String?)
    /// Opens a web link in the Mac's default browser. The Mac answers with
    /// ``ServerMessage/finished(id:failure:)`` and the same number. It refuses links of other kinds.
    case openLink(url: URL, id: Int)
    /// Asks for live video of a display, or of the main one if `display` is `nil`. The Mac answers with
    /// ``ServerMessage/screen(displays:showing:)`` and then sends a ``VideoPacket`` for each frame, or
    /// answers with ``ServerMessage/screenFailed(message:)``. A new command replaces the last one. With
    /// sound, the Mac also sends a ``SoundPacket`` for each piece of what it plays.
    case showScreen(display: UInt32? = nil, withSound: Bool = false)
    /// Says that the phone has shown a frame, or an earlier one if they arrived together. The Mac waits
    /// for these, so that frames don't queue up on a slow network.
    case screenShown(frame: UInt32)
    /// Says that the phone has received a piece of sound, and all the earlier ones.
    case soundReceived(packet: UInt32)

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

/// What the iPhone wants a connection for.
public enum ConnectionPurpose: String, Codable, Sendable, Hashable {
    /// The remote control. The Mac sends its status. Each phone has one of these at a time, so a new
    /// one ends the last.
    case remote
    /// One task, such as sending a file. The Mac sends only answers, and the phone's other
    /// connections stay open.
    case task
    /// Live video of the Mac's screen. Each phone has one of these at a time.
    case screen
}

/// A message from the Mac to the iPhone, once they have paired.
public enum ServerMessage: Codable, Sendable, Hashable {
    /// The iPhone may now send commands. Lists the apps it can open, and says how to wake the Mac later.
    case welcome(installedApps: [InstalledApp], wake: WakeDetails? = nil)
    /// The Mac's volume and running apps. Sent after ``welcome(installedApps:wake:)`` and whenever
    /// they change.
    case status(ServerStatus)
    /// The Mac's model, system, battery and free space. Sent after
    /// ``welcome(installedApps:wake:)`` and whenever they change.
    case device(details: DeviceDetails)
    /// The icons of running apps. Each icon is sent once, after the first
    /// ``status(_:)`` that lists its app.
    case appIcons([AppIcon])
    /// A command could not be carried out. The message is written for the user.
    case commandFailed(message: String)
    /// The Mac has carried out a ``RemoteCommand/run(steps:onlyIn:id:)``,
    /// ``RemoteCommand/openLink(url:id:)`` or ``RemoteCommand/getFile(file:id:)`` command, or stopped
    /// because something failed. The failure is written for the user.
    case finished(id: Int, failure: String?)
    /// The Mac has saved the file of a ``RemoteCommand/startFile(name:size:id:)`` command, or couldn't.
    /// The failure is written for the user.
    case fileReceived(id: Int, failure: String?)
    /// The user wants to send a file from the Mac. The phone gets it with
    /// ``RemoteCommand/getFile(file:id:)``, on a connection for a task.
    case fileOffered(OfferedFile)
    /// The answer to a ``RemoteCommand/setClipboard(item:id:)`` or
    /// ``RemoteCommand/getClipboard(id:)`` command.
    case clipboard(ClipboardReply, id: Int)
    /// The Mac's displays, and the one that the next frames show.
    case screen(displays: [MacDisplay], showing: UInt32)
    /// The Mac can't show its screen, or has stopped. The message is written for the user.
    case screenFailed(message: String)

    enum ClipboardCodingKeys: String, CodingKey {
        case _0 = "reply"
        case id
    }

    enum FileOfferedCodingKeys: String, CodingKey {
        case _0 = "file"
    }

    enum StatusCodingKeys: String, CodingKey {
        case _0 = "status"
    }

    enum AppIconsCodingKeys: String, CodingKey {
        case _0 = "icons"
    }
}

/// A file that the Mac can send to the phone.
public struct OfferedFile: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    /// The size in bytes.
    public var size: Int

    public init(id: UUID = UUID(), name: String, size: Int) {
        self.id = id
        self.name = name
        self.size = size
    }
}

/// What the Mac did with a clipboard command.
public enum ClipboardReply: Codable, Sendable, Hashable {
    /// The item from the iPhone is on the Mac's clipboard.
    case stored
    /// The item that was on the Mac's clipboard.
    case item(ClipboardItem)
    /// It didn't work. The message is written for the user.
    case failed(message: String)

    enum ItemCodingKeys: String, CodingKey {
        case _0 = "item"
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

    /// The app in front, or `nil` if it doesn't appear in the Dock.
    public var frontApp: RunningApp? { runningApps.first(where: \.isActive) }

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

/// A display that is connected to the Mac.
public struct MacDisplay: Codable, Sendable, Hashable, Identifiable {
    public var id: UInt32
    public var name: String

    public init(id: UInt32, name: String) {
        self.id = id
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

public enum MediaKey: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute

    public var id: Self { self }

    public var title: String {
        switch self {
        case .playPause: "Play or Pause"
        case .nextTrack: "Next Track"
        case .previousTrack: "Previous Track"
        case .volumeUp: "Volume Up"
        case .volumeDown: "Volume Down"
        case .mute: "Mute"
        }
    }
}

public enum PowerAction: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case lock, sleepDisplay, wakeDisplay, sleep, restart, shutDown

    public var id: Self { self }

    public var title: String {
        switch self {
        case .lock: "Lock Screen"
        case .sleepDisplay: "Turn Display Off"
        case .wakeDisplay: "Turn Display On"
        case .sleep: "Sleep"
        case .restart: "Restart"
        case .shutDown: "Shut Down"
        }
    }

    public var systemImage: String {
        switch self {
        case .lock: "lock"
        case .sleepDisplay: "display"
        case .wakeDisplay: "sun.max"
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
