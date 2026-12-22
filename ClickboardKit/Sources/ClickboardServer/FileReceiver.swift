import Communicate
import Foundation

/// Writes a file from a phone to a temporary folder, and moves it to its place once all of it has arrived.
actor FileReceiver {
    private let name: String
    private let size: Int
    private let folder: URL
    private let file: FileHandle
    private var received = 0

    /// - Parameters:
    ///   - name: The name that the phone gave. It can be any text.
    ///   - size: How many bytes will follow.
    /// - Throws: An error whose description is shown to the user on the phone.
    init(name: String, size: Int) throws {
        // Leaves out folders and characters that file names can't have. A name that starts with a dot
        // would hide the file.
        let safeName = Message.data(Data(), name: name).fileName.map { String($0.drop { $0 == "." }) } ?? ""
        self.name = safeName.isEmpty ? "File" : safeName
        self.size = size
        guard size >= 0 else { throw HostError("The Mac can’t save “\(self.name)”.") }
        folder = .temporaryDirectory.appending(path: "Clickboard-\(UUID().uuidString)", directoryHint: .isDirectory)
        let space = try? URL.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let space, space < Int64(size) {
            throw HostError("There isn’t enough space on the Mac for “\(self.name)”.")
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: self.name)
            try Data().write(to: url)
            file = try FileHandle(forWritingTo: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw HostError("The Mac can’t save “\(self.name)”. \(error.localizedDescription)")
        }
    }

    var isComplete: Bool { received == size }

    func append(_ piece: Data) throws {
        received += piece.count
        guard received <= size else { throw HostError("The device sent more of “\(name)” than it announced.") }
        do {
            try file.write(contentsOf: piece)
        } catch {
            throw HostError("The Mac can’t save “\(name)”. \(error.localizedDescription)")
        }
    }

    /// Moves the complete file to `destination`, with a number after its name if that is taken.
    @discardableResult
    func save(in destination: URL) throws -> URL {
        defer { discard() }
        let source = folder.appending(path: name)
        do {
            try file.close()
            // macOS checks a file with this mark before it opens it for the first time, like a download.
            var quarantined = source
            var values = URLResourceValues()
            values.quarantineProperties = [
                kLSQuarantineAgentNameKey as String: "Clickboard",
                kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            ]
            try quarantined.setResourceValues(values)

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
            throw HostError("The Mac couldn’t save “\(name)” in \(destination.lastPathComponent). \(error.localizedDescription)")
        }
    }

    /// Deletes what has arrived.
    func discard() {
        try? file.close()
        try? FileManager.default.removeItem(at: folder)
    }
}
