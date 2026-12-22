import ClickboardKit
import Testing

@Suite("Attached keyboard")
struct HardwareKeyTests {
    private func key(_ usage: Int, _ characters: String = "", _ modifiers: Set<Modifier> = []) -> Key? {
        HardwareKey.key(usage: usage, characters: characters, modifiers: modifiers)
    }

    @Test("Keys that don't type text are sent as keys, whatever is held down")
    func specialKeys() {
        #expect(key(0x29, "UIKeyInputEscape") == .escape)
        #expect(key(0x2B, "\t") == .tab)
        #expect(key(0x28, "\r", [.shift]) == .returnKey)
        #expect(key(0x2A, "\u{8}", [.option]) == .delete)
        #expect(key(0x4C) == .forwardDelete)
        #expect(key(0x28, "\r") == nil && key(0x58, "\u{3}") == nil && key(0x2A, "\u{8}") == nil)
        #expect([0x50, 0x4F, 0x52, 0x51].map { key($0) } == [.leftArrow, .rightArrow, .upArrow, .downArrow])
        #expect([0x4A, 0x4D, 0x4B, 0x4E].map { key($0) } == [.home, .end, .pageUp, .pageDown])
        #expect(key(0x3A) == .function(1) && key(0x45) == .function(12))
    }

    @Test("Letters become shortcuts only with Command or Control")
    func shortcuts() {
        #expect(key(0x06, "c", [.command]) == .character("c"))
        #expect(key(0x06, "C", [.command, .shift]) == .character("c"))
        #expect(key(0x04, "a", [.control]) == .character("a"))
        #expect(key(0x2C, " ", [.control]) == .space)
        #expect(key(0x38, "/", [.command, .shift]) == .character("/"))
        #expect(key(0x06, "c") == nil)
        #expect(key(0x06, "C", [.shift]) == nil)
        #expect(key(0x08, "e", [.option]) == nil)
        #expect(key(0x2C, " ") == nil)
    }

    @Test("A modifier alone sends nothing")
    func modifiersAlone() {
        #expect(key(0xE3, "", [.command]) == nil)
        #expect(key(0xE0, "\u{0}", [.control]) == nil)
        #expect(key(0x46, "UIKeyInputPrintScreen", [.command]) == nil)
    }

    @Test("Keys wait for the text that was typed before them")
    func order() {
        var queue = PressedKeyQueue()
        #expect(queue.key(.upArrow, []) == [PressedKey(.upArrow, [])])
        queue.typed()
        queue.typed()
        #expect(queue.key(.character("a"), [.command]) == [])
        queue.typed()
        #expect(queue.key(.escape, []) == [])
        #expect(queue.received() == [])
        #expect(queue.received() == [PressedKey(.character("a"), [.command])])
        #expect(queue.received() == [PressedKey(.escape, [])])
        // The on-screen keyboard types without a press.
        #expect(queue.received() == [])
    }

    @Test("A press that types nothing holds up the next key only until the queue is emptied")
    func accents() {
        var queue = PressedKeyQueue()
        queue.typed()
        #expect(queue.key(.leftArrow, []) == [])
        #expect(queue.empty() == [PressedKey(.leftArrow, [])])
        #expect(queue.key(.leftArrow, []) == [PressedKey(.leftArrow, [])])
    }

    @Test("Keys for moving and deleting repeat, but not in shortcuts with Command")
    func repeating() {
        #expect(HardwareKey.repeats(.leftArrow, modifiers: [.shift, .option]))
        #expect(HardwareKey.repeats(.delete, modifiers: [.option]))
        #expect(!HardwareKey.repeats(.delete, modifiers: [.command]))
        #expect(!HardwareKey.repeats(.character("w"), modifiers: [.control]))
        #expect(!HardwareKey.repeats(.escape, modifiers: []))
    }
}
