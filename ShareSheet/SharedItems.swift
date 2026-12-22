import ClickboardKit
import Foundation
import UniformTypeIdentifiers

extension NSExtensionItem {
    /// The files and links in what the user shared.
    var sharedItems: [ItemSender.Item] {
        (attachments ?? []).compactMap { $0.sharedItem(title: attributedContentText?.string) }
    }
}

extension NSItemProvider {
    /// What Clickboard can send, or `nil` if there is nothing that it understands.
    ///
    /// - Parameter title: What the app calls the shared item, such as the title of a web page.
    fileprivate func sharedItem(title: String?) -> ItemSender.Item? {
        let types = registeredContentTypes
        // Apps list the original format first. A link counts as data too, some apps share a text that
        // describes the item, and some add data that only they can read, which has no filename
        // extension. None of those is a file.
        let isFile = types.contains { $0.conforms(to: .fileURL) }
        let fileType = types.first { type in
            type.conforms(to: .data) && !type.conforms(to: .url)
                && (isFile || !type.conforms(to: .plainText) && type.preferredFilenameExtension != nil)
        }
        if let fileType {
            let (kind, symbol) = if fileType.conforms(to: .movie) { ("Video", "video") }
                else if fileType.conforms(to: .image) { ("Photo", "photo") }
                else { ("File", "doc") }
            return .init(name: suggestedName ?? kind, symbol: symbol) {
                let copy = try await self.copy(of: fileType)
                return .file(copy.url, whenDone: copy.delete)
            }
        }
        guard types.contains(where: { $0.conforms(to: .url) }) else { return nil }
        let linkName = title.flatMap { $0.isEmpty ? nil : $0 } ?? suggestedName ?? "Link"
        return .init(name: isFile ? suggestedName ?? "Folder" : linkName, symbol: isFile ? "folder" : ItemSender.Item.linkSymbol) {
            let url = try await self.url()
            guard url.isFileURL else { return .link(url) }
            if url.hasDirectoryPath { throw MacTaskError("Clickboard can’t send folders. Compress the folder first.") }
            let isScoped = url.startAccessingSecurityScopedResource()
            return .file(url) { if isScoped { url.stopAccessingSecurityScopedResource() } }
        }
    }

    private func copy(of type: UTType) async throws -> TemporaryCopy {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadFileRepresentation(for: type) { file, _, _ in
                // The system deletes the file when this returns.
                if let copy = file.flatMap({ try? TemporaryCopy(of: $0) }) {
                    continuation.resume(returning: copy)
                } else {
                    continuation.resume(throwing: MacTaskError("This iPhone can’t read the item. It may still be in iCloud."))
                }
            }
        }
    }

    private func url() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: MacTaskError("Clickboard can’t read the link."))
                }
            }
        }
    }
}
