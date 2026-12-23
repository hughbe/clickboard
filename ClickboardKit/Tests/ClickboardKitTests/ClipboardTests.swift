import AppKit
@testable import ClickboardKit
@testable import ClickboardServer
import Communicate
import Foundation
import Testing
import UniformTypeIdentifiers

/// Makes a picture. Noise can't be compressed much, so it makes a large file.
private func picture(width: Int, height: Int, noise: Bool = false, noisyRows: Int? = nil, alpha: Double = 1, as type: UTType = .png) throws -> Data {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: alpha))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if noise {
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        var state: UInt32 = 1
        for index in 0..<(width * (noisyRows ?? height)) {
            state = state &* 1_664_525 &+ 1_013_904_223
            bytes[index] = (state >> 4) | 0xFF00_0000
        }
    }
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func pictureData(_ item: ClipboardItem) throws -> Data {
    guard case .picture(let data) = item.content else { throw ClipboardError("Not a picture") }
    return data
}

@Suite("Clipboard items")
struct ClipboardItemTests {
    @Test("Small pictures in common formats are sent unchanged, and others become PNG or JPEG", arguments: [
        (UTType.png, UTType.png), (.jpeg, .jpeg), (.gif, .gif), (.tiff, .png), (.heic, .jpeg),
    ])
    func formats(from original: UTType, to expected: UTType) async throws {
        let data = try picture(width: 60, height: 40, as: original)
        let sent = try pictureData(try await ClipboardItem(.picture(data)).preparedForSending())
        #expect(Picture.commonType(of: sent) == expected)
        #expect((sent == data) == (original == expected))
        let image = try #require(Picture.decode(sent, maximumPixels: 1000))
        #expect(image.width == 60 && image.height == 40)
    }

    @Test("A picture that is too large is made smaller until it fits in a message")
    func largePicture() async throws {
        let data = try picture(width: 3000, height: 2000, noise: true)
        #expect(data.count > Clickboard.maximumMessageSize)
        let item = try await ClipboardItem(.picture(data), isPrivate: true).preparedForSending()
        #expect(item.isPrivate)
        #expect(Picture.commonType(of: try pictureData(item)) == .jpeg)
        let message = try Message.clickboard(ServerMessage.clipboard(.item(item), id: .max))
        #expect(message.content.count <= Clickboard.maximumMessageSize)
    }

    @Test("Transparent parts of a picture become white when it has to be a JPEG file, not black")
    func transparency() throws {
        // Only the top half is noise. The rest stays transparent.
        let data = try picture(width: 400, height: 400, noise: true, noisyRows: 200, alpha: 0)
        let jpeg = try #require(Picture.fitted(data, maximumSize: data.count - 1))
        #expect(Picture.commonType(of: jpeg) == .jpeg)
        let image = try #require(NSBitmapImageRep(data: jpeg))
        let color = try #require(image.colorAt(x: 200, y: 300)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.95 && color.greenComponent > 0.95 && color.blueComponent > 0.95)
    }

    @Test("The longest text fits in a message, whatever its characters, and longer text is refused")
    func longText() async throws {
        let longest = ClipboardItem(.text(String(repeating: "\u{1}", count: ClipboardItem.maximumTextSize)))
        let message = try Message.clickboard(RemoteCommand.setClipboard(item: try await longest.preparedForSending(), id: .max))
        #expect(message.content.count <= Clickboard.maximumMessageSize)
        await #expect(throws: ClipboardError("The text is too long to send.")) {
            try await ClipboardItem(.text(String(repeating: "a", count: ClipboardItem.maximumTextSize + 1))).preparedForSending()
        }
    }

    @Test("Data that isn't a picture is refused")
    func notAPicture() async {
        await #expect(throws: ClipboardError.self) {
            try await ClipboardItem(.picture(Data("not a picture".utf8))).preparedForSending()
        }
    }
}

/// These use a clipboard of their own, so they leave the user's alone.
@Suite("Mac clipboard")
struct MacClipboardTests {
    // `withUniqueName` can give two tests that start together the same name.
    let pasteboard = NSPasteboard(name: .init("ClickboardTests-\(UUID().uuidString)"))
    var clipboard: MacClipboard { MacClipboard(name: pasteboard.name) }

    private func copy(_ contents: [NSPasteboard.PasteboardType: Data]) {
        let item = NSPasteboardItem()
        for (type, data) in contents { item.setData(data, forType: type) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    @Test("Text, links and pictures come back as they were written, and stay private")
    func roundTrip() async throws {
        defer { pasteboard.releaseGlobally() }
        let link = try #require(URL(string: "https://example.com/a?b=c"))
        for content in [ClipboardItem.Content.text("Héllo 👋\nline"), .link(link), .picture(try picture(width: 20, height: 10)), .picture(try picture(width: 20, height: 10, as: .jpeg))] {
            for isPrivate in [false, true] {
                let item = ClipboardItem(content, isPrivate: isPrivate)
                try clipboard.write(item)
                #expect(try await clipboard.read() == item)
            }
        }
    }

    @Test("Apps that paste only TIFF pictures can paste one from the phone")
    func tiff() throws {
        defer { pasteboard.releaseGlobally() }
        try clipboard.write(ClipboardItem(.picture(try picture(width: 20, height: 10, as: .jpeg))))
        let tiff = try #require(pasteboard.data(forType: .tiff))
        #expect(NSBitmapImageRep(data: tiff)?.pixelsWide == 20)
        #expect(throws: ClipboardError.self) { try clipboard.write(ClipboardItem(.picture(Data([1, 2, 3])))) }
        #expect(pasteboard.data(forType: .tiff) != nil, "A picture that can't be read must leave the clipboard as it was")
    }

    @Test("The most useful form is chosen when an app copies several")
    func severalForms() async throws {
        defer { pasteboard.releaseGlobally() }
        let address = Data("https://example.com/cat.png".utf8)
        let png = try picture(width: 20, height: 10)
        // A browser that copies a picture adds its address. A spreadsheet adds a picture of the cells.
        copy([.URL: address, .string: address, .png: png])
        #expect(try await clipboard.read().content == .picture(png))
        copy([.string: Data("1\t2".utf8), .png: png])
        #expect(try await clipboard.read().content == .text("1\t2"))
        copy([.string: Data("Example".utf8), .URL: address])
        #expect(try await clipboard.read().content == .text("Example"))
        copy([.string: address])
        #expect(try await clipboard.read().content == .text("https://example.com/cat.png"))
    }

    @Test("An empty clipboard, a file and other content are explained")
    func unsupported() async throws {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        await #expect(throws: ClipboardError("The Mac’s clipboard is empty.")) { try await clipboard.read() }
        copy([.fileURL: Data("file:///tmp/a.txt".utf8), .string: Data("a.txt".utf8)])
        await #expect(throws: ClipboardError("The Mac’s clipboard has a file. Clickboard can copy text, links and pictures.")) { try await clipboard.read() }
        copy([.sound: Data([1])])
        await #expect(throws: ClipboardError("Clickboard can copy text, links and pictures. The Mac’s clipboard has something else.")) { try await clipboard.read() }
    }
}

extension EndToEndTests {
    @Test("The phone sends its clipboard to the Mac and gets the Mac's")
    func clipboard() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)

        #expect(try await client.clipboardItem() == ClipboardItem(.text("From the Mac")))
        try await client.sendToClipboard(ClipboardItem(.text("From the phone")))
        // Paste, pressed after the item is sent, must paste that item.
        client.send(.key(.character("v"), modifiers: [.command]))
        await eventually { host.commands.count == 2 }
        #expect(host.commands.first == .setClipboard(item: ClipboardItem(.text("From the phone")), id: 0))

        host.clipboardContents = .success(ClipboardItem(.picture(try picture(width: 3000, height: 2000, noise: true)), isPrivate: true))
        let received = try await client.clipboardItem()
        #expect(received.isPrivate)
        #expect(Picture.commonType(of: try pictureData(received)) == .jpeg)

        host.clipboardContents = .failure(ClipboardError("The Mac’s clipboard is empty."))
        await #expect(throws: ClipboardError("The Mac’s clipboard is empty.")) { try await client.clipboardItem() }
        await #expect(throws: ClipboardError("The Mac couldn’t change its clipboard.")) {
            try await client.sendToClipboard(ClipboardItem(.link(URL(string: "refused://x")!)))
        }
        #expect(client.alert == nil)
        client.disconnect()
        await #expect(throws: ClipboardError("Clickboard isn’t connected to the Mac.")) { try await client.clipboardItem() }
    }

    @Test("The pointer keeps moving while macOS asks about the clipboard, and the phone can stop waiting")
    func clipboardPermission() async throws {
        let port = try await startServer()
        defer { server.stop() }
        let client = await pairedClient(port: port)
        host.isAskingUser = true

        let givenUp = Task { try await client.clipboardItem() }
        try await Task.sleep(for: .milliseconds(100))
        client.send(.moveBy(dx: 1, dy: 1))
        await eventually { host.commands == [.moveBy(dx: 1, dy: 1)] }
        givenUp.cancel()
        await #expect(throws: CancellationError.self) { try await givenUp.value }

        // The late answer to the first request must not answer the second.
        host.clipboardContents = .success(ClipboardItem(.text("Second")))
        let second = Task { try await client.clipboardItem() }
        try await Task.sleep(for: .milliseconds(100))
        host.isAskingUser = false
        #expect(try await second.value == ClipboardItem(.text("Second")))

        host.isAskingUser = true
        let cutOff = Task { try await client.clipboardItem() }
        try await Task.sleep(for: .milliseconds(100))
        client.disconnect()
        await #expect(throws: ClipboardError("The connection was lost before the Mac answered.")) { try await cutOff.value }
        host.isAskingUser = false
    }
}
