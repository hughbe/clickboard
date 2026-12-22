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
        #expect(try json(ClientMessage.command(.moveBy(dx: 4, dy: -2))) == #"{"command":{"command":{"moveBy":{"dx":4,"dy":-2}}}}"#)
        #expect(try json(ClientMessage.command(.key(.character("c"), modifiers: [.command]))) == #"{"command":{"command":{"key":{"key":{"character":{"character":"c"}},"modifiers":["command"]}}}}"#)
        #expect(try json(ClientMessage.pair(code: "012345")) == #"{"pair":{"code":"012345"}}"#)
        #expect(try json(ServerMessage.pairingFailed(attemptsLeft: 2)) == #"{"pairingFailed":{"attemptsLeft":2}}"#)
    }

    @Test("Every kind of command survives a round trip")
    func roundTrip() throws {
        let commands: [RemoteCommand] = [
            .moveBy(dx: 1.5, dy: -3), .mouse(button: .right, action: .click), .scroll(dx: 0, dy: 12),
            .type(text: "Héllo 👋\n"), .key(.function(5), modifiers: [.shift, .option]), .key(.escape),
            .media(.playPause), .setVolume(0.25), .activateApp(processID: 42), .hideApp(processID: 1),
            .quitApp(processID: 7), .openApp(bundleID: "com.apple.Safari"), .power(.sleep),
        ]
        for command in commands {
            let message = try Message.clickboard(ClientMessage.command(command))
            #expect(try message.decode(ClientMessage.self) == .command(command))
        }
        let server = ServerInfo(id: UUID(), name: "Studio")
        let replies: [ServerMessage] = [
            .hello(server), .pairingRequired, .paired(token: "abc"), .welcome(installedApps: [InstalledApp(bundleID: "a", name: "A")]),
            .status(ServerStatus(volume: 0.5, isMuted: false, runningApps: [RunningApp(processID: 3, bundleID: nil, name: "X")])),
            .appIcons([AppIcon(processID: 3, png: Data([1, 2]))]), .pairingUnavailable,
            .commandFailed(message: "No"),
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

    @Test("Turning the phone moves the pointer the same way however it is tilted")
    func airMouseDirections() {
        let flat = SIMD3<Double>(0, 0, -1)       // Lying face up: gravity points out of the back.
        let upright = SIMD3<Double>(0, -1, 0)    // Standing on its bottom edge.
        // Turning left is a rotation around the axis that points up.
        let turnLeftFlat = PointerMath.airMouseDelta(rotationRate: [0, 0, 1], gravity: flat, interval: 0.1, sensitivity: 100)
        let turnLeftUpright = PointerMath.airMouseDelta(rotationRate: [0, 1, 0], gravity: upright, interval: 0.1, sensitivity: 100)
        #expect(turnLeftFlat.dx == -10 && turnLeftFlat.dy == 0)
        #expect(turnLeftUpright.dx == -10)
        // Tilting the top up moves the pointer up.
        let tiltUp = PointerMath.airMouseDelta(rotationRate: [1, 0, 0], gravity: flat, interval: 0.1, sensitivity: 100)
        #expect(tiltUp.dy == -10 && tiltUp.dx == 0)
        // Held sideways with its top to the left, the phone's -y axis points right on screen, and
        // tilting the top of the screen up turns the phone around that axis.
        let sideways = PointerMath.airMouseDelta(rotationRate: [0, -1, 0], gravity: flat, screenRight: [0, -1, 0], interval: 0.1, sensitivity: 100)
        #expect(sideways.dy == -10 && sideways.dx == 0)
        // A phone held almost still doesn't drift.
        let still = PointerMath.airMouseDelta(rotationRate: [0.01, 0.02, -0.01], gravity: flat, interval: 0.1, sensitivity: 100)
        #expect(still.dx == 0 && still.dy == 0)
    }
}
