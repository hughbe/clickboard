#if os(macOS)
import AppKit
import ClickboardKit

/// Reads and changes the Mac's clipboard.
struct MacClipboard: Sendable {
    /// Password managers add this type to what they copy. See nspasteboard.org.
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    var name = NSPasteboard.Name.general

    /// Reads what was copied last.
    ///
    /// macOS may ask the user first, and the read doesn't return until they answer. It runs off the
    /// main actor so that the phone can move the pointer meanwhile.
    @concurrent
    func read() async throws -> ClipboardItem {
        let pasteboard = NSPasteboard(name: name)
        let types = pasteboard.types ?? []
        guard !types.isEmpty else { throw ClipboardError("The Mac’s clipboard is empty.") }
        guard !types.contains(.fileURL) else {
            throw ClipboardError("The Mac’s clipboard has a file. Clickboard can copy text, links and pictures.")
        }
        let readable: [NSPasteboard.PasteboardType] = [.string, .URL, .png, .tiff, Self.jpeg]
        guard types.contains(where: readable.contains) else {
            throw ClipboardError("Clickboard can copy text, links and pictures. The Mac’s clipboard has something else.")
        }
        guard let content = content(of: pasteboard) else {
            throw ClipboardError("The Mac didn’t let Clickboard read its clipboard. On the Mac, open System Settings > Privacy & Security > Paste from Other Apps, and allow Clickboard Server.")
        }
        return ClipboardItem(content, isPrivate: types.contains(Self.concealedType))
    }

    /// Replaces what is on the clipboard.
    func write(_ item: ClipboardItem) throws {
        let entry = NSPasteboardItem()
        switch item.content {
        case .text(let text):
            entry.setString(text, forType: .string)
        case .link(let url):
            entry.setString(url.absoluteString, forType: .URL)
            entry.setString(url.absoluteString, forType: .string)
        case .picture(let data):
            guard let type = Picture.commonType(of: data) else { throw ClipboardError("The Mac can’t read this picture.") }
            entry.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
            // Many Mac apps paste only PNG and TIFF pictures. A TIFF file is large, so it is made
            // when an app asks for it.
            entry.setDataProvider(TIFFProvider(picture: data), forTypes: [.tiff])
        }
        if item.isPrivate { entry.setString("", forType: Self.concealedType) }
        let pasteboard = NSPasteboard(name: name)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([entry]) else { throw ClipboardError("The Mac couldn’t change its clipboard.") }
    }

    private static let jpeg = NSPasteboard.PasteboardType("public.jpeg")

    /// Apps often copy the same thing in several forms, so this chooses the most useful one.
    private func content(of pasteboard: NSPasteboard) -> ClipboardItem.Content? {
        let text = pasteboard.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
        let link = pasteboard.string(forType: .URL).flatMap { URL(string: $0) }
        // A browser that copies a picture or a link adds its address as text.
        if let text, text != link?.absoluteString { return .text(text) }
        for type in [.png, Self.jpeg, .tiff] {
            if let data = pasteboard.data(forType: type) { return .picture(data) }
        }
        return link.map { .link($0) } ?? text.map { .text($0) }
    }
}

/// Makes a TIFF version of a picture when an app pastes it.
private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    let picture: Data

    init(picture: Data) {
        self.picture = picture
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let tiff = NSImage(data: picture)?.tiffRepresentation { item.setData(tiff, forType: type) }
    }
}
#endif
