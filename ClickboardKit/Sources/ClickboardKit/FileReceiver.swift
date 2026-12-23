import Communicate
import Foundation

/// Writes a file from the other device to a temporary folder, and moves it to its place once all of it has
/// arrived.
package actor FileReceiver {
    /// The device that saves the file. Only the words in the messages differ.
    package enum Saver: Sendable {
        case mac, phone

        fileprivate var subject: String { self == .mac ? "The Mac" : "This device" }
        fileprivate var place: String { self == .mac ? "the Mac" : "this device" }
    }

    private let saver: Saver
    private let name: String
    private let size: Int
    private let folder: URL
    private let file: FileHandle
    private var received = 0

    /// - Parameters:
    ///   - name: The name that the other device gave. It can be any text.
    ///   - size: How many bytes will follow.
    /// - Throws: ``MacTaskError`` with a message for the user on the phone.
    package init(name: String, size: Int, on saver: Saver) throws {
        self.saver = saver
        // Leaves out folders and characters that file names can't have. A name that starts with a dot
        // would hide the file.
        let safeName = Message.data(Data(), name: name).fileName.map { String($0.drop { $0 == "." }) } ?? ""
        self.name = safeName.isEmpty ? "File" : safeName
        self.size = size
        guard size >= 0 else { throw MacTaskError("\(saver.subject) can’t save “\(self.name)”.") }
        folder = .temporaryDirectory.appending(path: "Clickboard-\(UUID().uuidString)", directoryHint: .isDirectory)
        let space = try? URL.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let space, space < Int64(size) {
            throw MacTaskError("There isn’t enough space on \(saver.place) for “\(self.name)”.")
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: self.name)
            try Data().write(to: url)
            file = try FileHandle(forWritingTo: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw MacTaskError("\(saver.subject) can’t save “\(self.name)”. \(error.localizedDescription)")
        }
    }

    package var isComplete: Bool { received == size }

    /// How much of the file has arrived, from 0 to 1.
    package var progress: Double { size == 0 ? 1 : Double(received) / Double(size) }

    package func append(_ piece: Data) throws {
        received += piece.count
        guard received <= size else { throw MacTaskError("The other device sent more of “\(name)” than it announced.") }
        do {
            try file.write(contentsOf: piece)
        } catch {
            throw MacTaskError("\(saver.subject) can’t save “\(name)”. \(error.localizedDescription)")
        }
    }

    /// Moves the complete file to `destination`, with a number after its name if that is taken.
    @discardableResult
    package func save(in destination: URL) throws -> URL {
        defer { discard() }
        let source = folder.appending(path: name)
        do {
            try file.close()
            #if os(macOS)
            // macOS checks a file with this mark before it opens it for the first time, like a download.
            var quarantined = source
            var values = URLResourceValues()
            values.quarantineProperties = [
                kLSQuarantineAgentNameKey as String: "Clickboard",
                kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            ]
            try quarantined.setResourceValues(values)
            #endif

            let base = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
            for number in 1... {
                let candidate = number == 1 ? name : "\(base) \(number)" + (type.isEmpty ? "" : ".\(type)")
                let target = destination.appending(path: candidate)
                do {
                    // This fails if there is such a file, so it never replaces one.
                    try FileManager.default.moveItem(at: source, to: target)
                    return target
                } catch CocoaError.fileWriteFileExists where number < 10_000 {
                    continue
                }
            }
            throw CocoaError(.fileWriteFileExists)
        } catch {
            throw MacTaskError(saver == .mac
                ? "The Mac couldn’t save “\(name)” in \(destination.lastPathComponent). \(error.localizedDescription)"
                : "This device couldn’t save “\(name)”. \(error.localizedDescription)")
        }
    }

    /// Deletes what has arrived.
    package func discard() {
        try? file.close()
        try? FileManager.default.removeItem(at: folder)
    }
}
