# Clickboard

Clickboard turns an iPhone or iPad into a trackpad, keyboard and remote control for a Mac.

- **Trackpad**: move the pointer, tap to click, tap with two fingers to right-click, drag two
  fingers to scroll, and touch and hold to drag. Swipe with three fingers to open Mission Control (up),
  show the front app's windows (down), or change desktop (left or right).
- **See the Mac's screen**: on the Trackpad page, tap **Show Screen** for a live picture of the Mac. Tap
  something in the picture to click it. The iPhone can play the Mac's sound as well.
- **Air mouse**: hold the pad and point the iPhone to move the pointer. The experimental Table
  mode follows the iPhone as you slide it on a table, in short, quick strokes.
- **Keyboard**: type with the iPhone's keyboard, press keys it lacks, and use shortcuts.
- **Shared clipboard**: on the Keyboard page, put what you copied on the iPhone on the Mac's
  clipboard, or the other way round. It copies text, links and pictures, and only when you tap a
  button.
- **Send files**: also on the Keyboard page, choose photos, videos or other files, and they are saved
  in the Mac's Downloads folder.
- **Share to your Mac**: choose Clickboard in the share sheet of another iPhone app. Photos, videos and
  files are saved in the Mac's Downloads folder, and web links open in the Mac's browser.
- **Receive files from the Mac**: drop files on Clickboard's menu bar icon on the Mac while the iPhone app
  is open, and they are saved on the iPhone.
- **Windows**: on the Buttons page, move the front window to half of the screen, fill the screen with
  it, center it, move it to the next display, or put it back where it was.
- **Your own buttons**: on the Buttons page, make buttons that press a shortcut or a media key,
  open an app, move a window or type some text. Choose each button's name, icon, color and place on the page. A button can show always,
  or only while one app is in front on the Mac. It can also do several things in order, such as open
  Notes and then press ⌘N. You can back up your buttons to a file and restore them on another iPhone.
- **Quick access**: run one of your buttons without opening the app, from Control Center, the Lock
  Screen, the Action button, Siri or the Shortcuts app.
- **Media**: also on the Buttons page, play, pause, skip tracks and set the volume.
- **Apps**: switch to, hide, quit and open apps.
- **Present**: go to the next or previous slide, point at a slide by turning the iPhone, and time
  the talk. The slide buttons and the timer are on the Lock Screen too. The slide buttons press the arrow
  keys, which work in Keynote, PowerPoint, Google Slides and full-screen PDFs.
- **Power**: lock, sleep, restart or shut down the Mac, or turn its display on or off.
- **Wake**: wake a sleeping Mac that you have paired with, and connect to it.
- **Mac details**: the Mac's battery level and free space are under its name at the top of the screen,
  and Settings also has its model and macOS version. The Mac's menu shows the same about a connected
  iPhone, without the free space.
- **Apple Watch (trial)**: change slides, play or pause, and run your buttons from your wrist.

With a keyboard attached to the iPhone or iPad, what you type goes straight to the Mac, and you don't
have to tap a field first. This includes the arrow keys, Escape, Tab, the function keys and shortcuts
such as ⌘C. iOS keeps a few shortcuts for itself, such as ⌘Tab, so those never reach the Mac. While a
search field or a sheet such as Settings is open, the keyboard works there.

On an iPad, the trackpad is beside the Buttons, Keyboard and Apps pages. An iPad doesn't have the air
mouse. The rest of this file says iPhone, but it applies to an iPad too.

## Requirements

- An iPhone with iOS 26 or an iPad with iPadOS 26, or later, and a Mac with macOS 26 or later, on the same network.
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
4. Select your team under Signing & Capabilities for the **Clickboard**, **Clickboard Controls** and
   **Clickboard Share** targets, then run the **Clickboard** scheme on your iPhone.
5. Choose your Mac on the iPhone and type the code that the Mac shows.

The first time you copy from the Mac, macOS may ask whether Clickboard Server may paste from other
apps. You can change the answer in System Settings, under Privacy & Security > Paste from Other Apps.
If a password manager marks what you copied as private, the iPhone doesn't show it, and removes it
from its clipboard after two minutes.

The first time you send a file, macOS may ask whether Clickboard Server may use your Downloads folder.
You can change the answer in System Settings, under Privacy & Security > Files & Folders.

If the Mac isn't listed, open **Connect by Address** in its menu and scan the QR code with the
iPhone's Camera app.

The iPhone's start page lists the Macs that you have paired with. Swipe left on one to forget it, for
example after you have sold that Mac. The iPhone doesn't have to be connected to it.

The Mac app is signed to run locally, so macOS stops accepting this permission after you rebuild
it, even though the switch still looks on. Select Clickboard Server in the list, click **−** to
remove it, then add the new build with **+**. Selecting your team for the **Clickboard Server**
target too gives it a signature that stays the same between builds.

## Wake the Mac

Tap **Wake** beside the Mac under **Paired Macs** on the start page. The button appears once the iPhone has
connected to a Mac with this version of Clickboard. For it to work:

- **Wake for network access** must be on in the Mac's System Settings. It is under Energy, or on a laptop
  under Battery > Options. Many laptops can wake only while they are plugged in.
- The Mac must be asleep and not shut down, and Clickboard must have been running when it went to sleep.
- The iPhone must be on the same network. Some networks don't pass these messages on to a sleeping Mac.

The iPhone tries for about 45 seconds, and then turns on the Mac's display. The Mac may still ask for its
password.

## Quick access

First make a button on the Buttons page. Then do one of these:

- **Control Center or the Lock Screen**: add Clickboard's **Run a Button** control and choose the
  button that it runs.
- **Action button**: in Settings, under Action Button, choose **Controls** and then Clickboard's
  control.
- **Siri**: say "Run Screenshot in Clickboard", with the name of your button.
- **Shortcuts**: add Clickboard's **Run a Button** action to a shortcut.

The iPhone connects to the Mac that it last used, and has to be unlocked. If a button shows only while
one app is in front, that app has to be in front here too. If a button doesn't work, its control shows
a warning triangle until the button works again or you open Clickboard.

## Apple Watch

This is a trial, to find out whether taps on the Watch reach the Mac quickly enough. After each tap, the
Watch shows how long it took. It also says how much of that the iPhone needed to connect to the Mac, if it
had to, and whether the iPhone was locked.

To try it, use a real iPhone and Watch. In the iOS 27.3 simulator, an iPhone app can't exchange messages
with a Watch.

1. Pair the iPhone with the Mac in the app first.
2. In Xcode, choose your team for the **Clickboard Watch** target too, and run the **Clickboard** scheme on
   the iPhone. If the app doesn't appear on your Watch, install it from the Watch app on the iPhone.
3. Open Clickboard on the Watch. The iPhone has to be nearby, but it can be locked. Commands go to the Mac
   that it last connected to.

**Next** also works by tapping two fingers together, on a Watch that has the Double Tap gesture. The iPhone
stays connected to the Mac for about 20 seconds after each tap, so the next tap is faster.

Once the Watch app is installed, the key that the Mac recognizes the iPhone by can be read while the iPhone
is locked, if you have unlocked it since it started. Without the Watch app, it can be read only while the
iPhone is unlocked.

## See the Mac's screen

Tap **Show Screen** on the Trackpad page. Then:

- Tap something in the picture to click it, or tap it with two fingers to right-click.
- Touch and hold something, then move your finger to drag it.
- Drag without holding first to move the pointer, as on the trackpad. Beside the picture, a tap clicks
  where the pointer is.
- Pinch to zoom in, which makes small buttons easier to tap. The picture follows the pointer when you move
  it, and stays still when you tap.

The keyboard button types on the Mac. If the Mac has several displays, another button switches between
them. To make every tap click where the pointer is, turn off **Click Where You Tap** in Settings.

The speaker button plays the Mac's sound on the iPhone, a moment after the Mac plays it. It is off each
time you open the picture. The Mac keeps playing the sound too, so turn down its volume if you want to
hear only the iPhone.

The first time, macOS asks whether Clickboard Server can record the screen. Allow it in System Settings,
under **Privacy & Security > Screen & System Audio Recording**. macOS may ask you to quit Clickboard and
open it again. It may also ask again from time to time.

While an iPhone shows the screen, Clickboard's menu on the Mac names it and says whether it can hear the
sound. The Mac captures sound only while the speaker button is on. It stops capturing when you close the
picture, or five seconds after the iPhone stops answering.

## Receive files from the Mac

Open Clickboard on the iPhone and connect to the Mac. Then drop files on Clickboard's icon in the Mac's
menu bar, or click the icon and choose **Send Files…**. If several devices are connected, the Mac asks
which one to send to.

The files are saved in the Files app, under **On My iPhone > Clickboard**. Keep the iPhone app open until
they arrive. If the connection drops, a file that was on its way fails, and those still waiting are sent
once the iPhone connects again. The Mac's menu shows how far each file is, and what went wrong if one
fails. Clickboard doesn't send folders, so compress a folder first.

## Present

Tap the play button at the top of the screen. While the Present page is open, the slide buttons and the
timer are also on the Lock Screen and in the Dynamic Island. iOS asks there, the first
two times, whether to allow Live Activities from Clickboard.

The buttons work while the iPhone is locked, and connect to the Mac again if they need to. iOS starts each
tap separately, so leave a moment between taps. Two quick ones can arrive in the wrong order. When the
talk reaches its limit, the time stops at 0:00. It turns red and counts the extra time at your next tap, or
earlier if iOS updates it.

Closing the Present page removes the buttons from the Lock Screen.

## Share to your Mac

Pair the iPhone with the Mac in the app first. Then tap the share button in another app, such as Photos,
Files or Safari, and choose **Clickboard**. If it isn't in the row of apps, tap **More**.

If you have paired with one Mac, Clickboard sends the items straight away. With several, it asks which
one to use. Keep the sheet open until it closes by itself, because iOS may stop it when you leave.

Clickboard doesn't send folders or plain text. Compress a folder in the Files app first, and use the
shared clipboard for text.

## Folders

| Folder | Contents |
| ------ | -------- |
| `iOS` | The iPhone and iPad app |
| `Controls` | The extension with the control for Control Center and the slide buttons on the Lock Screen |
| `Watch` | The Apple Watch app |
| `WatchLink` | The messages between the iPhone app and `Watch` |
| `ShareSheet` | The extension that other apps show in the share sheet |
| `QuickAccess` | What the buttons outside the app do, for the iPhone app and `Controls` |
| `Sending` | Sending files and links, for the iPhone app and `ShareSheet` |
| `Shared` | The settings and the connection that the iPhone app and both extensions use |
| `macOS` | The Mac menu bar app |
| `ClickboardKit` | A Swift package with the code behind both apps, and its tests |
| `legacy/WindowsServer` | The original C# server |

`ClickboardKit` has two libraries. `ClickboardKit` holds the messages the two apps exchange and
`RemoteClient`, the iPhone's connection to a Mac. `ClickboardServer` holds `RemoteServer`, which
pairs phones and receives their commands, and `MacHostController`, which carries them out.

The Windows server uses the original app's protocol, so it doesn't work with this iPhone app.

## Protocol

The apps connect with Communicate, using the Bonjour service type `_clickboard._tcp`. Each
message is a Communicate message that holds JSON, for example:

```json
{"moveBy":{"dx":4,"dy":-2}}
```

`RemoteCommand` and `ServerMessage` in
[Messages.swift](ClickboardKit/Sources/ClickboardKit/Messages.swift) define every message.

1. The iPhone connects to the Mac, and Communicate encrypts the connection and pairs the devices.
   The first time, the Mac shows a six-digit code and the iPhone asks for it. After that they
   recognize each other by their saved keys.
2. The iPhone sends `begin` to say what the connection is for. The steps below describe `remote`, the
   connection that the app keeps open.
3. The Mac sends `welcome` with the apps it can open and the addresses to wake it with, then `status`
   with its volume and running apps, and `status` again whenever they change. It sends each running
   app's icon once, in `appIcons`. Each device also sends `device` with its model, system and battery
   when they connect and when these change. The Mac adds its free space.
4. The iPhone sends a `RemoteCommand` for each thing the user does. If the Mac can't carry one out,
   it answers with `commandFailed`.

A connection for a `task` runs a button from outside the app or from the Watch, or transfers files and
links. It works beside the remote's connection, and the Mac sends only answers on it. To send a file, the iPhone sends
`startFile` with the name and size, and then the contents in pieces of up to 1 MB. The Mac writes them
to a temporary folder, moves the finished file to Downloads and answers with `fileReceived`. It never
replaces a file that is already there. To open a link, the iPhone sends `openLink`, and the Mac answers
with `finished`. The Mac opens only `http` and `https` links.

To send a file to the iPhone, the Mac sends `fileOffered` on the `remote` connection, with the file's name
and size. The iPhone opens a `task` connection and asks for the file with `getFile`, and the Mac sends its
contents in the same way. The iPhone answers with `fileSaved`, which says what went wrong if it couldn't
save the file. The Mac offers each file only to the device that the user chose.

The screen also has a connection of its own, which begins with the purpose `screen`, so that a large
frame doesn't hold up the pointer. The iPhone sends `showScreen`, with a display's number if the user
chose one. The Mac answers with `screen`, which lists the displays, or with `screenFailed`. It then sends
each frame as a message of the type `public.data` with HEVC video, up to 30 times a second and only when
the screen changes. `VideoPacket` describes the format. The iPhone confirms each frame with
`screenShown`. At most three frames can be unconfirmed, and after that the Mac waits and continues with
the newest one. A tap on the picture sends `moveTo` with the display's number and the place on it, from 0 to
1 in each direction, and then a click.

If `showScreen` asks for sound, the Mac also sends messages of the type `public.audio`, each with about
20 milliseconds of 48 kHz stereo sound that isn't compressed. `SoundPacket` describes the format. The Mac
leaves out silence. The iPhone confirms the pieces with `soundReceived`, and the Mac leaves sound out
while about a second of it is unconfirmed. The iPhone collects 0.1 seconds before it starts to play.

If the connection drops, the iPhone connects to the same Mac again without a code. It keeps trying for
a few minutes, and it discards what the user does in the meantime, because a click that arrives late
could land on something else. When the Mac app quits or the Mac goes to sleep, it says goodbye first,
and the iPhone doesn't try again.

To wake the Mac, the iPhone sends a Wake-on-LAN message to the Mac's last known IP addresses and tries to
connect to it, which can also wake a Mac. It repeats both until the Mac answers. The Wake-on-LAN message
isn't broadcast to the whole network, because iOS allows that only for apps that Apple has approved.

The Mac closes the connection if an iPhone that it hasn't paired with sends a command. The iPhone
sends no commands to a Mac that it hasn't paired with. After ten wrong codes in ten minutes, the Mac
stops pairing with new iPhones for a while.

### Security

Everything the apps send is encrypted, including what you type. The keys combine P-256 with the
post-quantum method ML-KEM-768. Someone who records the connection can still see when and how much
you type, and Bonjour announces the Mac's name to the network.

The pairing code also protects against a device that pretends to be your Mac, or that sits between
the iPhone and the Mac. Such a device can test only one guess for each code you type.

The encryption uses published designs and Apple's CryptoKit, but nobody outside the project has
reviewed it. [Communicate's protocol article](https://github.com/hughbe/Communicate/blob/master/swift/Sources/Communicate/Communicate.docc/Protocol.md)
describes it.

Each app keeps its secret key in the keychain. If you rebuild the Mac app without a signing team,
macOS treats it as a different app and asks whether it may use the key. Choose **Always Allow**. If
you don't allow it, every iPhone has to pair again.

## Tests

```bash
cd ClickboardKit && swift test
```

The tests connect a client to a server on this Mac. The server passes commands to an object that
records them, so running the tests doesn't move the pointer or type anything.

GitHub runs these tests and builds both apps for every pull request and every change to `master`.
