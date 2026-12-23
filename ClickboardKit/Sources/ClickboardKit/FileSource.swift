import Foundation

/// Reads a file in pieces that fit in a message.
package actor FileSource {
    /// It must fit in ``Clickboard/maximumMessageSize``.
    private static let pieceSize = 1 << 20

    package nonisolated let name: String
    /// The size in bytes when the file was opened.
    package nonisolated let size: Int
    private let file: FileHandle
    private var position = 0

    /// Opens a file.
    ///
    /// - Throws: ``MacTaskError`` with a message for the user.
    package init(_ url: URL) throws {
        name = url.lastPathComponent
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else {
            throw MacTaskError("Clickboard can’t send folders. Compress “\(name)” first.")
        }
        do {
            file = try FileHandle(forReadingFrom: url)
            size = Int(try file.seekToEnd())
            try file.seek(toOffset: 0)
        } catch {
            throw MacTaskError("Clickboard can’t read “\(name)”.")
        }
    }

    deinit {
        try? file.close()
    }

    /// The next piece, or `nil` after the last one.
    ///
    /// - Throws: ``MacTaskError`` with a message for the user, also if the file has become shorter.
    package func next() throws -> Data? {
        guard position < size else { return nil }
        guard let piece = try? file.read(upToCount: min(Self.pieceSize, size - position)), !piece.isEmpty else {
            throw MacTaskError("Clickboard can’t read “\(name)”.")
        }
        position += piece.count
        return piece
    }

    /// How much of the file has been read, from 0 to 1.
    package var progress: Double { size == 0 ? 1 : Double(position) / Double(size) }
}
