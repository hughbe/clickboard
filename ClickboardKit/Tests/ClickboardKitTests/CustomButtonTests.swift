import AppKit
@testable import ClickboardKit
@testable import ClickboardServer
import Foundation
import Testing

@Suite("Custom buttons")
struct CustomButtonTests {
    @Test("Each kind of button sends the command it describes")
    func commands() {
        let shortcut = CustomButton(title: "A", action: .shortcut(key: .character("5"), modifiers: [.command, .shift]))
        #expect(shortcut.command == .key(.character("5"), modifiers: [.command, .shift]))
        #expect(shortcut.summary == "⇧⌘5")
        let app = CustomButton(title: "B", action: .openApp(bundleID: "com.apple.Safari", name: "Safari"))
        #expect(app.command == .openApp(bundleID: "com.apple.Safari"))
        #expect(app.summary == "Opens Safari")
        #expect(CustomButton(title: "C", action: .type(text: "Hi", pressesReturn: false)).command == .type(text: "Hi"))
        #expect(CustomButton(title: "C", action: .type(text: "Hi", pressesReturn: true)).command == .type(text: "Hi\n"))
    }

    @Test("A button needs a title and something to do")
    func isComplete() {
        #expect(CustomButton(title: "A", action: .shortcut(key: .space, modifiers: [])).isComplete)
        #expect(!CustomButton(title: " \n", action: .shortcut(key: .space, modifiers: [])).isComplete)
        #expect(!CustomButton(title: "A", action: .openApp(bundleID: "", name: "")).isComplete)
        #expect(!CustomButton(title: "A", action: .type(text: "", pressesReturn: true)).isComplete)
    }

    @Test("Buttons keep their order and contents when they are saved, and unreadable data is refused")
    func saving() throws {
        var buttons = CustomButtons(CustomButton.suggestions + [
            CustomButton(title: "Héllo 👋", symbol: "globe", color: .pink, action: .type(text: "“Quotes”\nand lines", pressesReturn: true)),
            CustomButton(title: "Safari", action: .openApp(bundleID: "com.apple.Safari", name: "Safari")),
        ])
        #expect(CustomButtons(rawValue: buttons.rawValue) == buttons)

        var changed = buttons.all[1]
        changed.title = "Changed"
        let count = buttons.all.count
        buttons.save(changed)
        #expect(buttons.all[1] == changed && buttons.all.count == count)
        buttons.save(CustomButton(title: "New", action: .shortcut(key: .tab, modifiers: [])))
        #expect(buttons.all.last?.title == "New" && buttons.all.count == count + 1)

        #expect(CustomButtons(rawValue: "") == nil)
        #expect(CustomButtons(rawValue: "[]") == CustomButtons())
    }

    @Test("Buttons are grouped by the app they need in front, and each group keeps its own order")
    func groups() {
        func button(_ title: String, in app: InstalledApp? = nil) -> CustomButton {
            CustomButton(title: title, action: .shortcut(key: .space, modifiers: []), onlyIn: app)
        }
        let safari = InstalledApp(bundleID: "com.apple.Safari", name: "Safari")
        let mail = InstalledApp(bundleID: "com.apple.mail", name: "Mail")
        var buttons = CustomButtons([
            button("S1", in: safari), button("A1"), button("M1", in: mail), button("S2", in: safari), button("A2"),
        ])
        func titles() -> [[String]] { buttons.groups.map { $0.buttons.map(\.title) } }
        #expect(titles() == [["A1", "A2"], ["M1"], ["S1", "S2"]])
        #expect(buttons.groups.map(\.app) == [nil, mail, safari])

        var group = buttons.groups[2]
        group.buttons.reverse()
        buttons.update(group)
        #expect(titles() == [["A1", "A2"], ["M1"], ["S2", "S1"]])
        group = buttons.groups[1]
        group.buttons = []
        buttons.update(group)
        #expect(titles() == [["A1", "A2"], ["S2", "S1"]])
        #expect(CustomButtons(rawValue: buttons.rawValue) == buttons)
        #expect(CustomButtons().groups.isEmpty)

        // The system can report a different name from the one that was saved.
        buttons.save(button("S3", in: InstalledApp(bundleID: safari.bundleID, name: "Safari Browser")))
        #expect(titles() == [["A1", "A2"], ["S2", "S1", "S3"]])
    }

    @Test("Buttons saved before they could belong to an app always show")
    func savedWithoutApp() throws {
        let saved = #"[{"action":{"type":{"pressesReturn":true,"text":"Hi"}},"color":"red","id":"6B0E5B0C-6D0B-4B43-8B7D-0A4B0E0C1D2E","symbol":"star","title":"Hello"}]"#
        let buttons = try #require(CustomButtons(rawValue: saved))
        #expect(buttons.groups.map(\.app) == [nil])
        #expect(buttons.all.map(\.command) == [.type(text: "Hi\n")])
    }

    @Test("The Mac reports at most one app in front")
    @MainActor
    func frontApp() {
        #expect(MacHostController().status().runningApps.count(where: \.isActive) <= 1)
        let finder = RunningApp(processID: 1, bundleID: "com.apple.finder", name: "Finder")
        let safari = RunningApp(processID: 2, bundleID: "com.apple.Safari", name: "Safari", isActive: true)
        #expect(ServerStatus(runningApps: [finder, safari]).frontApp == safari)
        #expect(ServerStatus(runningApps: [finder]).frontApp == nil)
    }

    @Test("Every symbol exists, and every suggestion is complete and uses one of them")
    func symbols() {
        #expect(Set(CustomButton.symbols).count == CustomButton.symbols.count)
        for symbol in CustomButton.symbols {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
        for suggestion in CustomButton.suggestions {
            #expect(suggestion.isComplete && CustomButton.symbols.contains(suggestion.symbol), "\(suggestion.title)")
        }
    }

    @Test("Every key in the list is on the keyboard, once, and has its own name")
    func keys() {
        let keys = Key.groups.flatMap(\.keys)
        #expect(Set(keys).count == keys.count)
        #expect(Set(keys.map(\.title)).count == keys.count)
        for key in keys {
            #expect(KeyCodes.position(for: key, on: [:]) != nil, "\(key.title)")
        }
    }

    @Test("Arrow, page and function keys have the flags that a real keyboard gives them")
    func keyFlags() {
        #expect(KeyCodes.flags(for: .upArrow, modifiers: [.control]) == [.maskControl, .maskSecondaryFn, .maskNumericPad])
        #expect(KeyCodes.flags(for: .function(5), modifiers: []) == .maskSecondaryFn)
        #expect(KeyCodes.flags(for: .pageDown, modifiers: []) == .maskSecondaryFn)
        #expect(KeyCodes.flags(for: .character("c"), modifiers: [.command]) == .maskCommand)
        #expect(KeyCodes.flags(for: .returnKey, modifiers: []) == [])
    }
}
