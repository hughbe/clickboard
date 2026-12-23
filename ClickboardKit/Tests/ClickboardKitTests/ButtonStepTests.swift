@testable import ClickboardKit
@testable import ClickboardServer
import Foundation
import Testing

private let notes = CustomButton.Step.openApp(bundleID: "com.apple.Notes", name: "Notes")
private let newNote = CustomButton.Step.shortcut(key: .character("n"), modifiers: [.command])
private let heading = CustomButton.Step.type(text: "Shopping", pressesReturn: true)
private let quickNote: [RemoteCommand] = [
    .openApp(bundleID: "com.apple.Notes"), .key(.character("n"), modifiers: [.command]), .type(text: "Shopping\n"),
]

@MainActor
extension RecordingHost {
    /// Puts an app in front after a while, as opening it does.
    func bringToFront(_ bundleID: String, after delay: Duration = .zero) {
        Task {
            try? await Task.sleep(for: delay)
            changeStatus { $0.runningApps = [RunningApp(processID: 20, bundleID: bundleID, name: bundleID, isActive: true)] }
        }
    }
}

@MainActor
@Suite("Button steps", .timeLimit(.minutes(1)))
struct StepRunnerTests {
    let host = RecordingHost()

    private func runner(openingTimeout: Duration = .seconds(5)) -> StepRunner {
        StepRunner(host: host, openingTimeout: openingTimeout, settlingTime: .milliseconds(50), gap: .milliseconds(10))
    }

    @Test("Keys are pressed only once the app that was opened is in front")
    func waitsForApp() async throws {
        host.onOpen = { _ in
            #expect(host.commands.count == 1)
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                #expect(host.commands.count == 1)
                host.bringToFront("com.apple.Notes")
            }
        }
        try await runner().run([notes, newNote, heading])
        #expect(host.commands == quickNote)
    }

    @Test("The remaining steps are skipped if the app doesn't come to the front or can't be opened")
    func appMissing() async {
        await #expect { try await runner(openingTimeout: .milliseconds(300)).run([notes, newNote]) } throws: {
            $0.localizedDescription == "Notes didn’t come to the front in time, so the Mac skipped the steps after it."
        }
        #expect(host.commands == [quickNote[0]])
        await #expect(throws: HostError.self) {
            try await runner().run([.openApp(bundleID: "missing", name: "Missing"), newNote])
        }
        #expect(host.commands.count == 1)
    }

    @Test("A window is moved once the app that was opened has one")
    func waitsForWindow() async throws {
        host.onOpen = { host.bringToFront($0) }
        host.missingWindows = 3
        try await runner().run([notes, .window(action: .leftHalf), newNote])
        #expect(host.commands == [quickNote[0], .window(action: .leftHalf), quickNote[1]])

        // Without an app to wait for, there is no reason to think that a window will appear.
        host.commands = []
        host.missingWindows = 1
        await #expect(throws: NoWindowError.self) { try await runner().run([.window(action: .fill)]) }
        #expect(host.commands.isEmpty)
    }

    @Test("Media keys don't depend on the app in front, but need the same permission as other keys")
    func mediaKeys() async throws {
        try await runner().run([.media(key: .playPause)])
        #expect(host.commands == [.media(.playPause)])
        host.currentStatus.canControlInput = false
        await #expect(throws: HostError.self) { try await runner().run([.media(key: .playPause)]) }
        try await runner().run([.media(key: .mute)])
        #expect(host.commands == [.media(.playPause), .media(.mute)])
    }

    @Test("Nothing is typed into another app that the user switches to")
    func userSwitches() async {
        host.onOpen = { host.bringToFront($0) }
        await #expect {
            async let running: Void = runner().run([notes, .wait(seconds: 2), heading])
            try await Task.sleep(for: .seconds(1))
            host.bringToFront("com.example.chat")
            try await running
        } throws: {
            $0.localizedDescription == "Notes was no longer in front, so the Mac skipped the remaining steps."
        }
        #expect(host.commands == [quickNote[0]])
    }

    @Test("A shortcut can switch to another app on purpose")
    func shortcutSwitches() async throws {
        host.onOpen = { host.bringToFront($0) }
        async let running: Void = runner().run([notes, .shortcut(key: .tab, modifiers: [.command]), .wait(seconds: 0.5), heading])
        await eventually { host.commands.count == 2 }
        host.bringToFront("com.example.chat")
        try await running
        #expect(host.commands.last == quickNote[2])
    }

    @Test("An app that opens last doesn't have to come to the front")
    func opensLast() async throws {
        try await runner().run([newNote, notes])
        #expect(host.commands == [quickNote[1], quickNote[0]])
    }

    @Test("Waiting takes as long as it says, within limits")
    func waiting() async throws {
        let start = ContinuousClock.now
        try await runner().run([.wait(seconds: -5), newNote])
        #expect(ContinuousClock.now - start >= .milliseconds(500))
        #expect(host.commands.count == 1)
    }

    @Test("Without permission to press keys, the Mac says so and doesn't open the next app")
    func noPermission() async {
        host.currentStatus.canControlInput = false
        await #expect(throws: HostError.self) { try await runner().run([newNote, notes]) }
        #expect(host.commands.isEmpty)
    }
}

extension EndToEndTests {
    private func button(_ title: String, _ steps: CustomButton.Step...) -> CustomButton {
        CustomButton(title: title, steps: steps)
    }

    @Test("A button with several steps runs on the Mac, while the pointer keeps moving")
    func buttonSteps() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        host.onOpen = { host.bringToFront($0, after: .milliseconds(200)) }

        client.press(button("Quick Note", notes, newNote, heading))
        #expect(client.runningButton?.title == "Quick Note")
        // A second tap must not run the steps twice.
        client.press(button("Again", notes, newNote))
        client.send(.moveBy(dx: 1, dy: 1))
        await eventually { client.runningButton == nil }
        #expect(client.alert == nil)
        #expect(host.commands.filter { $0 != .moveBy(dx: 1, dy: 1) } == quickNote)
        #expect(host.commands.firstIndex(of: .moveBy(dx: 1, dy: 1)) == 1)

        // A button with one step is sent as that step.
        client.press(button("One", heading))
        await eventually { host.commands.count == 5 }
        #expect(client.runningButton == nil && host.commands.last == quickNote[2])

        client.press(button("Broken", newNote, .openApp(bundleID: "missing", name: "Missing"), heading))
        await eventually { client.alert != nil }
        #expect(client.alert == "That app is no longer installed on this Mac.")
        #expect(client.runningButton == nil && host.commands.count == 6)
        client.disconnect()
    }

    @Test("The user can stop a button and start another, and disconnecting stops one too")
    func stoppingSteps() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)

        client.press(button("Slow", newNote, .wait(seconds: 1), heading))
        await eventually { host.commands.count == 1 }
        client.stopRunningButton()
        #expect(client.runningButton == nil)
        client.press(button("Next", newNote, newNote))
        await eventually { client.runningButton == nil && host.commands.count == 3 }
        #expect(client.alert == nil)

        client.press(button("Slow", newNote, .wait(seconds: 1), heading))
        await eventually { host.commands.count == 4 }
        client.disconnect()
        #expect(client.runningButton == nil)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!host.commands.contains(quickNote[2]))
    }
}
