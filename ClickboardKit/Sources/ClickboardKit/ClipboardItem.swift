import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Something copied on one device that the other can paste.
public struct ClipboardItem: Codable, Sendable, Hashable {
    public enum Content: Codable, Sendable, Hashable {
        case text(String)
        case link(URL)
        /// An encoded picture. ``ClipboardItem/preparedForSending()`` makes it a PNG, JPEG or GIF file.
        case picture(Data)

        enum TextCodingKeys: String, CodingKey {
            case _0 = "string"
        }

        enum LinkCodingKeys: String, CodingKey {
            case _0 = "url"
        }

        enum PictureCodingKeys: String, CodingKey {
            case _0 = "data"
        }
    }

    public var content: Content
    /// Whether the app that copied the item marked it as private, as password managers do. It
    /// shouldn't be shown, or kept for long.
    public var isPrivate: Bool

    public init(_ content: Content, isPrivate: Bool = false) {
        self.content = content
        self.isPrivate = isPrivate
    }

    /// The longest text that can be sent, in bytes. JSON writes some characters as six bytes, so
    /// this keeps the message within ``Clickboard/maximumMessageSize``.
    static let maximumTextSize = 600_000
    /// The largest picture that can be sent, in bytes. JSON makes data a third larger.
    static let maximumPictureSize = 3_000_000

    /// A copy of the item that fits in a message. Pictures that are too large, or in a format that
    /// few apps can paste, are encoded again.
    ///
    /// - Throws: ``ClipboardError`` if the item can't be sent.
    @concurrent
    public func preparedForSending() async throws -> ClipboardItem {
        switch content {
        case .text(let text):
            guard text.utf8.count <= Self.maximumTextSize else { throw ClipboardError("The text is too long to send.") }
            return self
        case .link(let url):
            guard url.absoluteString.utf8.count <= Self.maximumTextSize else { throw ClipboardError("The link is too long to send.") }
            return self
        case .picture(let data):
            guard let fitted = Picture.fitted(data, maximumSize: Self.maximumPictureSize) else {
                throw ClipboardError("Clickboard can’t read this picture.")
            }
            return ClipboardItem(.picture(fitted), isPrivate: isPrivate)
        }
    }
}

/// Why an item couldn't be copied from one device to the other. The description is written for the
/// user.
public struct ClipboardError: LocalizedError, Sendable, Hashable {
    public var errorDescription: String?

    public init(_ message: String) {
        errorDescription = message
    }
}

/// Reads and encodes pictures.
public enum Picture {
    /// The formats that are sent as they are. Most apps can paste them.
    private static let commonTypes: [UTType] = [.png, .jpeg, .gif]

    /// The format of an encoded picture, or `nil` if it isn't a PNG, JPEG or GIF file.
    public static func commonType(of data: Data) -> UTType? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier)
        else { return nil }
        return commonTypes.contains(type) ? type : nil
    }

    /// Decodes a picture so that neither side is longer than `maximumPixels`.
    public static func decode(_ data: Data, maximumPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decode(source, maximumPixels: maximumPixels)
    }

    private static func decode(_ source: CGImageSource, maximumPixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Turns a photo that was taken with the phone on its side the right way up.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
        ] as CFDictionary)
    }

    /// Returns the picture unchanged if it is small enough and in a common format. Otherwise tries
    /// PNG for pictures that weren't compressed with a loss, then JPEG, then smaller sizes.
    static func fitted(_ data: Data, maximumSize: Int) -> Data? {
        if data.count <= maximumSize, commonType(of: data) != nil { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }

        let fullSize = max(width, height)
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        if type != .jpeg, type != .heic, type != .heif,
           let image = decode(source, maximumPixels: fullSize),
           let png = encode(image, as: .png), png.count <= maximumSize {
            return png
        }
        for size in [fullSize, 4096, 3072, 2048, 1024] where size <= fullSize {
            if let image = decode(source, maximumPixels: size).flatMap(onWhite),
               let jpeg = encode(image, as: .jpeg), jpeg.count <= maximumSize {
                return jpeg
            }
        }
        return nil
    }

    /// Draws the picture on white. JPEG has no transparency and would show it as black.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
