import ClickboardKit
import Communicate
import Foundation
import Testing

@Suite("Messages")
struct MessageTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try Message.clickboard(value).content, as: UTF8.self)
    }

    @Test("Messages encode as readable JSON")
    func readableJSON() throws {
        #expect(try json(RemoteCommand.moveBy(dx: 4, dy: -2)) == #"{"moveBy":{"dx":4,"dy":-2}}"#)
        #expect(try json(RemoteCommand.moveTo(display: 1, x: 0.5, y: 0.25)) == #"{"moveTo":{"display":1,"x":0.5,"y":0.25}}"#)
        let file = OfferedFile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "a.txt", size: 3)
        #expect(try json(ServerMessage.fileOffered(file)) == #"{"fileOffered":{"file":{"id":"00000000-0000-0000-0000-000000000001","name":"a.txt","size":3}}}"#)
        #expect(try json(RemoteCommand.key(.character("c"), modifiers: [.command])) == #"{"key":{"key":{"character":{"character":"c"}},"modifiers":["command"]}}"#)
        #expect(try json(ServerMessage.commandFailed(message: "No")) == #"{"commandFailed":{"message":"No"}}"#)
    }

    @Test("Every kind of command survives a round trip")
    func roundTrip() throws {
        let commands: [RemoteCommand] = [
            .moveBy(dx: 1.5, dy: -3), .mouse(button: .right, action: .click), .scroll(dx: 0, dy: 12),
            .type(text: "Héllo 👋\n"), .key(.function(5), modifiers: [.shift, .option]), .key(.escape),
            .media(.playPause), .setVolume(0.25), .activateApp(processID: 42), .hideApp(processID: 1),
            .quitApp(processID: 7), .window(action: .leftHalf), .openApp(bundleID: "com.apple.Safari"), .power(.sleep),
            .setClipboard(item: ClipboardItem(.text("Hi")), id: 1), .getClipboard(id: 2),
            .run(steps: [
                .openApp(bundleID: "a", name: "A"), .wait(seconds: 0.5), .shortcut(key: .tab, modifiers: [.shift]),
                .type(text: "Hi", pressesReturn: true), .window(action: .nextDisplay), .media(key: .playPause),
            ], id: 3), .stop(id: 3),
            .begin(purpose: .task), .run(steps: [], onlyIn: InstalledApp(bundleID: "a", name: "A"), id: 4),
            .startFile(name: "a.txt", size: 12, id: 5),
            .openLink(url: URL(string: "https://example.com/a?b=c#d")!, id: 6),
            .device(details: DeviceDetails(model: "iPhone 17", system: "iOS 26.0", battery: .init(percent: 5, isPluggedIn: true))),
            .begin(purpose: .screen), .showScreen(), .showScreen(display: 2, withSound: true), .screenShown(frame: 9), .soundReceived(packet: 8),
        ]
        for command in commands {
            #expect(try Message.clickboard(command).decode(RemoteCommand.self) == command)
        }
        let replies: [ServerMessage] = [
            .welcome(installedApps: [InstalledApp(bundleID: "a", name: "A")]),
            .status(ServerStatus(volume: 0.5, isMuted: false, runningApps: [RunningApp(processID: 3, bundleID: nil, name: "X")])),
            .device(details: DeviceDetails(model: "MacBook", system: "macOS 26.0", storage: .init(available: 1_000_000_000, total: 2_000_000_000))),
            .appIcons([AppIcon(processID: 3, png: Data([1, 2]))]),
            .commandFailed(message: "No"),
            .finished(id: 1, failure: nil), .finished(id: 2, failure: "No"),
            .fileReceived(id: 1, failure: nil), .fileReceived(id: 2, failure: "No"),
            .clipboard(.stored, id: 1), .clipboard(.failed(message: "No"), id: 2),
            .clipboard(.item(ClipboardItem(.link(URL(string: "https://example.com")!), isPrivate: true)), id: 3),
            .clipboard(.item(ClipboardItem(.picture(Data([1, 2])))), id: 4),
            .screen(displays: [MacDisplay(id: 1, name: "TV")], showing: 1), .screenFailed(message: "No"),
        ]
        for reply in replies {
            #expect(try Message.clickboard(reply).decode(ServerMessage.self) == reply)
        }
    }
}

@Suite("Pointer math")
struct PointerMathTests {
    @Test("Slow trackpad movements are not accelerated and fast ones are, up to three times")
    func trackpadAcceleration() {
        let slow = PointerMath.trackpadDelta(dx: 1, dy: 0, speed: 1)
        #expect(abs(slow.dx - 1.0833) < 0.001)
        let fast = PointerMath.trackpadDelta(dx: 100, dy: 0, speed: 1)
        #expect(fast.dx == 300)
        let doubled = PointerMath.trackpadDelta(dx: 0, dy: -1, speed: 2)
        #expect(doubled.dy < -2 && doubled.dx == 0)
    }

    @Test("Two fingers zoom if they move apart, and scroll if they move together")
    func twoFingers() {
        #expect(PointerMath.twoFingerGesture(spreadChange: 5, distance: 5) == nil)
        #expect(PointerMath.twoFingerGesture(spreadChange: 20, distance: 6) == .zoom)
        #expect(PointerMath.twoFingerGesture(spreadChange: -20, distance: 6) == .zoom)
        #expect(PointerMath.twoFingerGesture(spreadChange: 6, distance: 14) == .scroll)
        #expect(PointerMath.twoFingerGesture(spreadChange: 18, distance: 30) == .scroll)
    }

    @Test("A finger left on the trackpad after scrolling doesn't move the pointer")
    func trackpadMovements() {
        func movement(_ fingers: Int, most: Int, distance: Double = 20, dragging: Bool = false) -> PointerMath.TrackpadMovement? {
            PointerMath.trackpadMovement(fingers: fingers, maximumFingers: most, distance: distance, isDragging: dragging)
        }
        #expect(movement(1, most: 1) == .pointer)
        #expect(movement(2, most: 2) == .scroll)
        #expect(movement(1, most: 2) == nil)
        #expect(movement(1, most: 1, distance: 2) == nil)
        // Another finger touching during a drag must not turn it into a scroll.
        #expect(movement(2, most: 2, dragging: true) == .pointer)
    }
}
