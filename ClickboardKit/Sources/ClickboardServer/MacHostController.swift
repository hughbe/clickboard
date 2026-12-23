#if os(macOS)
import AppKit
import ApplicationServices
import AudioToolbox
import ClickboardKit
import CoreAudio
import IOKit.pwr_mgt
import Observation

/// Carries out commands on this Mac: moves the pointer, types, presses media keys, changes the
/// volume, manages apps and sleeps or restarts the Mac.
///
/// Moving the pointer and typing need Accessibility access. Without it the system ignores the
/// events, so ``canControlInput`` tells the user to grant it.
@Observable
@MainActor
public final class MacHostController: HostController {
    /// Whether this app has Accessibility access. Checked every two seconds.
    public private(set) var canControlInput = AXIsProcessTrusted()

    /// Whether a phone asked for the screen and this app didn't have the Screen Recording access it needs.
    public private(set) var needsScreenAccess = false

    @ObservationIgnored private let input = InputSynthesizer()
    @ObservationIgnored private let audio = AudioOutput()
    @ObservationIgnored private let pasteboard = MacClipboard()
    @ObservationIgnored private let windows = WindowArranger()
    @ObservationIgnored private var details = MacDetails.current()
    @ObservationIgnored private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    @ObservationIgnored private var iconCache: [Int32: Data] = [:]
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var trustCheck: Task<Void, Never>?

    /// The user's Downloads folder. macOS asks the user the first time something is saved there.
    public var filesFolder: URL { .downloadsDirectory }

    public init() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.statusDidChange() }
            }
        }
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let processID = app?.processIdentifier
            MainActor.assumeIsolated {
                // Another app may get the same process ID later.
                if let processID { self?.iconCache[processID] = nil }
            }
        })
        audio.onChange = { [weak self] in self?.statusDidChange() }
        trustCheck = Task { [weak self] in
            for round in 1... {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                // Every ten seconds for the battery, and every minute for the free space.
                if round % 5 == 0, !self.listeners.isEmpty { await self.updateDetails(withStorage: round % 30 == 0) }
                if self.needsScreenAccess, CGPreflightScreenCaptureAccess() { self.needsScreenAccess = false }
                let trusted = AXIsProcessTrusted()
                if trusted != self.canControlInput {
                    self.canControlInput = trusted
                    self.statusDidChange()
                }
            }
        }
    }

    isolated deinit {
        trustCheck?.cancel()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    /// Asks for Accessibility access, which macOS 27 calls Device Control and Data Access. The
    /// system adds this app to the list in System Settings and may show a prompt. This also opens the list, because the prompt only appears once.
    public func requestInputAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens the list in System Settings where the user allows this app to record the screen.
    public func requestScreenAccess() {
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: HostController

    public func wakeDetails(port: UInt16) async -> WakeDetails? {
        let interfaces = NetworkInterfaces.current()
        guard !interfaces.isEmpty else { return nil }
        return WakeDetails(interfaces: interfaces, port: port, isAllowed: await NetworkInterfaces.wakesForNetwork())
    }

    public func captureScreen(_ display: UInt32?, withSound: Bool) async throws -> ScreenCapture {
        // Asking adds this app to the list in System Settings, and shows a prompt the first time.
        needsScreenAccess = !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess()
        guard !needsScreenAccess else {
            throw HostError("To show the screen here, allow Clickboard Server to record it. On the Mac, open System Settings > Privacy & Security > Screen & System Audio Recording. Then try again.")
        }
        return try await ScreenRecorder.capture(display, withSound: withSound)
    }

    public func perform(_ command: RemoteCommand) async throws {
        switch command {
        case .moveBy(let dx, let dy):
            guard canControlInput else { return }
            input.move(dx: dx, dy: dy)
        case .moveTo(let display, let x, let y):
            let bounds = CGDisplayBounds(display)
            // The display may have been disconnected since the phone got its picture.
            guard canControlInput, !bounds.isEmpty else { return }
            input.move(to: CGPoint(
                x: min(bounds.minX + min(max(x, 0), 1) * bounds.width, bounds.maxX - 1),
                y: min(bounds.minY + min(max(y, 0), 1) * bounds.height, bounds.maxY - 1)
            ))
        case .mouse(let button, let action):
            guard canControlInput else { return }
            input.mouse(button, action)
        case .scroll(let dx, let dy):
            guard canControlInput else { return }
            input.scroll(dx: dx, dy: dy)
        case .type(let text):
            guard canControlInput else { return }
            input.type(text)
        case .key(let key, let modifiers):
            guard canControlInput else { return }
            input.press(key, modifiers: modifiers)
        case .media(.mute) where audio.toggleMute():
            break
        case .media(let key):
            guard canControlInput else { return }
            input.press(key)
        case .setVolume(let volume):
            audio.setVolume(volume)
        case .activateApp(let processID):
            guard let app = NSRunningApplication(processIdentifier: processID) else { return }
            guard let url = app.bundleURL else {
                app.activate()
                return
            }
            // macOS can ignore `activate()` from an app that isn't in front, and this one never
            // is. Opening a running app brings it to the front, as clicking it in the Dock does.
            try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .hideApp(let processID):
            NSRunningApplication(processIdentifier: processID)?.hide()
        case .quitApp(let processID):
            NSRunningApplication(processIdentifier: processID)?.terminate()
        case .openApp(let bundleID):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw HostError("That app is no longer installed on this Mac.")
            }
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            // An app can be in front before it is ready for key presses.
            let deadline = ContinuousClock.now + .seconds(10)
            while !app.isFinishedLaunching, !app.isTerminated, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
        case .window(let action):
            guard canControlInput else { throw HostError("Clickboard needs permission to control the Mac before it can move windows. Click its icon in the Mac’s menu bar to set it up.") }
            guard let app = NSWorkspace.shared.frontmostApplication else { throw NoWindowError() }
            try windows.perform(action, inProcess: app.processIdentifier)
        case .openLink(let url, _):
            _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
        case .power(let action):
            try perform(action)
        case .begin, .device, .run, .stop, .setClipboard, .getClipboard, .startFile, .getFile, .fileSaved, .showScreen, .screenShown, .soundReceived:
            // The server handles these itself, because the phone expects an answer.
            break
        }
    }

    public func clipboard() async throws -> ClipboardItem {
        try await pasteboard.read()
    }

    public func setClipboard(_ item: ClipboardItem) throws {
        try pasteboard.write(item)
    }

    public func status() -> ServerStatus {
        // Each app's own `isActive` could name two apps for a moment while the user switches.
        let frontProcessID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { app in
                RunningApp(
                    processID: app.processIdentifier,
                    bundleID: app.bundleIdentifier,
                    name: app.localizedName ?? app.bundleIdentifier ?? "App",
                    isActive: app.processIdentifier == frontProcessID,
                    isHidden: app.isHidden
                )
            }
        return ServerStatus(volume: audio.volume, isMuted: audio.isMuted, runningApps: apps, canControlInput: canControlInput)
    }

    public func deviceDetails() -> DeviceDetails { details }

    private func updateDetails(withStorage: Bool) async {
        var new = details
        new.battery = MacDetails.battery()
        if withStorage { new.storage = await MacDetails.storage() }
        guard new != details else { return }
        details = new
        statusDidChange()
    }

    public func installedApps() async -> [InstalledApp] {
        // Reading every app's bundle takes a few hundred milliseconds, so do it off the main actor.
        await Task.detached { Self.findInstalledApps() }.value
    }

    public func statusChanges() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners[id] = continuation
        Task { await updateDetails(withStorage: true) }
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.listeners[id] = nil }
        }
        return stream
    }

    // MARK: Helpers

    private func statusDidChange() {
        for listener in listeners.values {
            listener.yield()
        }
    }

    private func perform(_ action: PowerAction) throws {
        switch action {
        case .lock:
            guard canControlInput else { throw HostError("Clickboard needs permission to control the Mac before it can lock it. Click its icon in the menu bar to set it up.") }
            // Control-Command-Q is the system shortcut for Lock Screen.
            input.press(.character("q"), modifiers: [.control, .command])
        case .sleepDisplay:
            try Self.run("/usr/bin/pmset", "displaysleepnow")
        case .wakeDisplay:
            // Also keeps a Mac awake that the network woke, which otherwise sleeps again after a moment.
            var assertion = IOPMAssertionID(0)
            IOPMAssertionDeclareUserActivity("Clickboard" as CFString, kIOPMUserActiveLocal, &assertion)
        case .sleep:
            try Self.run("/usr/bin/pmset", "sleepnow")
        case .restart, .shutDown:
            let verb = action == .restart ? "restart" : "shut down"
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"System Events\" to \(verb)")?.executeAndReturnError(&error)
            if error != nil {
                throw HostError("Allow Clickboard to control System Events in System Settings > Privacy & Security > Automation, then try again.")
            }
        }
    }

    private static func run(_ path: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        try process.run()
    }

    public func icon(forProcess processID: Int32) -> Data? {
        if let cached = iconCache[processID] { return cached }
        guard let image = NSRunningApplication(processIdentifier: processID)?.icon else { return nil }
        let size = 64
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        let data = bitmap.representation(using: .png, properties: [:])
        iconCache[processID] = data
        return data
    }

    nonisolated private static func findInstalledApps() -> [InstalledApp] {
        let folders = [
            "/Applications", "/Applications/Utilities",
            "/System/Applications", "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ]
        var apps: [String: InstalledApp] = [:]
        for folder in folders {
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for item in contents where item.hasSuffix(".app") {
                let path = folder + "/" + item
                guard let bundleID = Bundle(path: path)?.bundleIdentifier, apps[bundleID] == nil else { continue }
                let name = (FileManager.default.displayName(atPath: path) as NSString).deletingPathExtension
                apps[bundleID] = InstalledApp(bundleID: bundleID, name: name)
            }
        }
        return apps.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Posts mouse and keyboard events.
@MainActor
private final class InputSynthesizer {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var buttonsDown: Set<MouseButton> = []
    private var lastPress: (button: MouseButton, time: TimeInterval, location: CGPoint, count: Int64)?
    private var scrollRemainder = CGPoint.zero
    private var lastMove: (target: CGPoint, time: TimeInterval)?

    /// Where the pointer is, including movements the system hasn't applied yet.
    ///
    /// The system takes a moment to apply a posted event and may round the position. Starting
    /// from the last target instead keeps quick movements from being lost and lets slow ones,
    /// of less than a point each, add up.
    private var location: CGPoint {
        let reported = CGEvent(source: nil)?.location ?? .zero
        guard let lastMove else { return reported }
        let isRecent = ProcessInfo.processInfo.systemUptime - lastMove.time < 0.1
        let isClose = hypot(reported.x - lastMove.target.x, reported.y - lastMove.target.y) < 1.5
        return isRecent || isClose ? lastMove.target : reported
    }

    func move(dx: Double, dy: Double) {
        let current = location
        move(from: current, to: Self.clamp(CGPoint(x: current.x + dx, y: current.y + dy), near: current))
    }

    func move(to target: CGPoint) {
        move(from: location, to: target)
    }

    private func move(from current: CGPoint, to target: CGPoint) {
        let (type, button): (CGEventType, CGMouseButton) =
            if buttonsDown.contains(.left) { (.leftMouseDragged, .left) }
            else if buttonsDown.contains(.right) { (.rightMouseDragged, .right) }
            else if buttonsDown.contains(.middle) { (.otherMouseDragged, .center) }
            else { (.mouseMoved, .left) }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: target, mouseButton: button) else { return }
        // Games and 3D apps read the distance instead of the position.
        event.setDoubleValueField(.mouseEventDeltaX, value: target.x - current.x)
        event.setDoubleValueField(.mouseEventDeltaY, value: target.y - current.y)
        event.post(tap: .cghidEventTap)
        lastMove = (target, ProcessInfo.processInfo.systemUptime)
    }

    func mouse(_ button: MouseButton, _ action: MouseAction) {
        switch action {
        case .press:
            post(button, down: true)
        case .release:
            post(button, down: false)
        case .click:
            post(button, down: true)
            post(button, down: false)
        }
    }

    func scroll(dx: Double, dy: Double) {
        // No finger moves this far at once, and larger numbers would not fit in the event.
        let limit = 10_000.0
        scrollRemainder.x += min(max(dx, -limit), limit)
        scrollRemainder.y += min(max(dy, -limit), limit)
        let x = scrollRemainder.x.rounded(.towardZero)
        let y = scrollRemainder.y.rounded(.towardZero)
        guard x != 0 || y != 0 else { return }
        scrollRemainder.x -= x
        scrollRemainder.y -= y
        // A positive wheel value moves the content down or right, as the protocol does.
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    func type(_ text: String) {
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if index > 0 { press(.returnKey, modifiers: []) }
            for chunk in TextChunks.split(line) {
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    event.post(tap: .cghidEventTap)
                }
            }
        }
    }

    func press(_ key: Key, modifiers: Set<Modifier>) {
        guard let position = KeyCodes.position(for: key, on: KeyCodes.currentLayout()) else { return }
        let modifiers = position.needsShift ? modifiers.union([.shift]) : modifiers
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: position.code, keyDown: down) else { continue }
            event.flags = KeyCodes.flags(for: key, modifiers: modifiers)
            event.post(tap: .cghidEventTap)
        }
    }

    func press(_ key: MediaKey) {
        // The key types from IOKit's ev_keymap.h.
        let type: Int = switch key {
        case .volumeUp: 0
        case .volumeDown: 1
        case .mute: 7
        case .playPause: 16
        case .nextTrack: 17
        case .previousTrack: 18
        }
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (type << 16) | (state << 8), data2: -1
            )?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private func post(_ button: MouseButton, down: Bool) {
        let location = location
        let now = ProcessInfo.processInfo.systemUptime
        if down {
            var count: Int64 = 1
            if let last = lastPress, last.button == button,
               now - last.time < NSEvent.doubleClickInterval,
               hypot(location.x - last.location.x, location.y - last.location.y) < 5 {
                count = last.count + 1
            }
            lastPress = (button, now, location, count)
            buttonsDown.insert(button)
        } else {
            buttonsDown.remove(button)
        }
        let (type, cgButton): (CGEventType, CGMouseButton) = switch (button, down) {
        case (.left, true): (.leftMouseDown, .left)
        case (.left, false): (.leftMouseUp, .left)
        case (.right, true): (.rightMouseDown, .right)
        case (.right, false): (.rightMouseUp, .right)
        case (.middle, true): (.otherMouseDown, .center)
        case (.middle, false): (.otherMouseUp, .center)
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: lastPress?.count ?? 1)
        event.post(tap: .cghidEventTap)
    }

    /// Keeps `point` on a display. A point between displays is moved onto the display the
    /// pointer is on.
    private static func clamp(_ point: CGPoint, near current: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        var display = CGDirectDisplayID()
        if CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 {
            return point
        }
        guard CGGetDisplaysWithPoint(current, 1, &display, &count) == .success, count > 0 else {
            return point
        }
        let bounds = CGDisplayBounds(display)
        return CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX - 1),
            y: min(max(point.y, bounds.minY), bounds.maxY - 1)
        )
    }
}

/// Reads and sets the volume of the default output device, and reports changes.
@MainActor
private final class AudioOutput {
    var onChange: (() -> Void)?
    private var device: AudioDeviceID?
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init() {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.observeDefaultDevice()
                self?.onChange?()
            }
        }
        observeDefaultDevice()
    }

    var volume: Double? {
        property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, as: Float32.self).map(Double.init)
    }

    var isMuted: Bool? {
        property(kAudioDevicePropertyMute, as: UInt32.self).map { $0 != 0 }
    }

    func setVolume(_ volume: Double) {
        setProperty(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(min(max(volume, 0), 1)))
        if volume > 0, isMuted == true {
            setProperty(kAudioDevicePropertyMute, UInt32(0))
        }
    }

    /// Mutes or unmutes the output. Returns `false` if the device can't be muted this way.
    func toggleMute() -> Bool {
        guard let isMuted else { return false }
        return setProperty(kAudioDevicePropertyMute, UInt32(isMuted ? 0 : 1))
    }

    private func observeDefaultDevice() {
        if let device {
            for (address, block) in deviceListeners {
                var address = address
                AudioObjectRemovePropertyListenerBlock(device, &address, .main, block)
            }
        }
        deviceListeners = []
        device = Self.defaultOutputDevice()
        guard let device else { return }
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var address = Self.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.onChange?() }
            }
            if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
                deviceListeners.append((address, block))
            }
        }
    }

    private func property<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, as type: Value.Type) -> Value? {
        guard let device else { return nil }
        var address = Self.address(selector)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var size = UInt32(MemoryLayout<Value>.size)
        let value = UnsafeMutablePointer<Value>.allocate(capacity: 1)
        defer { value.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee
    }

    @discardableResult
    private func setProperty<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ newValue: Value) -> Bool {
        guard let device else { return false }
        var address = Self.address(selector)
        var value = newValue
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value) == noErr
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
#endif
