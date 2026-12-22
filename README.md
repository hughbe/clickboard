# Clickboard

Clickboard turns an iPhone into a trackpad, keyboard and remote control for a Mac.

- **Trackpad**: move the pointer, tap to click, tap with two fingers to right-click, drag two
  fingers to scroll, and touch and hold to drag.
- **Air mouse**: hold the pad and point the iPhone to move the pointer. The experimental Table
  mode follows the iPhone as you slide it on a table, in short, quick strokes.
- **Keyboard**: type with the iPhone's keyboard, press keys it lacks, and use shortcuts.
- **Media**: play, pause, skip tracks and set the volume.
- **Apps**: switch to, hide, quit and open apps.
- **Power**: lock, sleep, restart or shut down the Mac.

## Requirements

- An iPhone with iOS 26 or later, and a Mac with macOS 26 or later, on the same network.
- Xcode 26 or later to build the apps.

Xcode downloads [Communicate](https://github.com/hughbe/Communicate), the networking library that
the apps use, from its `master` branch. To try changes to Communicate before pushing them, drag
your local copy of its folder into the Xcode project. Xcode then uses that copy.

## Run it

1. Open `Clickboard.xcodeproj` in Xcode.
2. Run the **Clickboard Server** scheme on your Mac. An arrow icon appears in the menu bar.
3. Click the icon, choose **Allow Access…**, and turn on Clickboard Server in the list that
   opens in System Settings. The list is called **Device Control and Data Access** on macOS 27
   and **Accessibility** on macOS 26. If the app isn't listed, click **+** and choose it. macOS
   ignores the app's pointer and key events until you do.
4. Select your team under Signing & Capabilities for the **Clickboard** target, then run it on
   your iPhone.
5. Choose your Mac on the iPhone and type the code that the Mac shows.

If the Mac isn't listed, open **Connect by Address** in its menu and scan the QR code with the
iPhone's Camera app.

The Mac app is signed to run locally, so macOS stops accepting this permission after you rebuild
it, even though the switch still looks on. Select Clickboard Server in the list, click **−** to
remove it, then add the new build with **+**. Selecting your team for the **Clickboard Server**
target too gives it a signature that stays the same between builds.

## Folders

| Folder | Contents |
| ------ | -------- |
| `iOS` | The iPhone app |
| `macOS` | The Mac menu bar app |
| `ClickboardKit` | A Swift package with the code behind both apps, and its tests |
| `legacy/WindowsServer` | The C# server from version 1 |

`ClickboardKit` has two libraries. `ClickboardKit` holds the messages the two apps exchange and
`RemoteClient`, the iPhone's connection to a Mac. `ClickboardServer` holds `RemoteServer`, which
pairs phones and receives their commands, and `MacHostController`, which carries them out.

The Windows server uses the version 1 protocol, so it doesn't work with this iPhone app.

## Protocol

The apps connect with Communicate, using the Bonjour service type `_clickboard._tcp`. Each
message is a Communicate message that holds JSON, for example:

```json
{"command":{"command":{"moveBy":{"dx":4,"dy":-2}}}}
```

`ClientMessage` and `ServerMessage` in
[Messages.swift](ClickboardKit/Sources/ClickboardKit/Messages.swift) define every message.

1. The Mac sends `hello` with its name and identifier.
2. An iPhone that paired before sends `authenticate` with the token it saved. Otherwise it sends
   `requestPairing`, and the Mac shows a six-digit code.
3. The iPhone sends the code with `pair`. The Mac replies with `paired` and a new token. After
   three wrong codes, the Mac closes the connection. After ten wrong codes within ten minutes
   from all phones together, or while three phones are waiting for a code, it replies to new
   requests with `pairingUnavailable`.
4. The Mac sends `welcome` with the apps it can open, then `status` with its volume and running
   apps, and `status` again whenever they change. It sends each running app's icon once, in
   `appIcons`.
5. The iPhone sends a `command` for each thing the user does.

The Mac closes the connection if an iPhone that hasn't paired sends a command.

### Security

The connection is not encrypted. Someone who can record traffic on your network can read what
you type and copy the pairing token. Use Clickboard on networks you trust, and don't type
passwords with it.

## Tests

```bash
cd ClickboardKit && swift test
```

The tests connect a client to a server on this Mac. The server passes commands to an object that
records them, so running the tests doesn't move the pointer or type anything.
