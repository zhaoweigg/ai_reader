import Foundation

struct LibraryBookShare {
    let file: URL
    let fileName: String

    init?(book: Book, file: URL) {
        guard BookFormat.detect(file) == book.format, Self.isShareableFile(file) else { return nil }
        self.file = file
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = book.title.components(separatedBy: invalid).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var title = ""
        for character in cleaned {
            guard title.utf8.count + String(character).utf8.count <= 180 else { break }
            title.append(character)
        }
        let suffix = file.lastPathComponent.lowercased().hasSuffix(".fb2.zip") ? "fb2.zip" : file.pathExtension
        fileName = (title.isEmpty ? "Book" : title) + "." + suffix
    }

    private static func isShareableFile(_ file: URL) -> Bool {
        guard file.isFileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeRegular
    }

    @MainActor
    func stage(in root: URL = FileManager.default.temporaryDirectory) throws -> LibraryBookShareCopy {
        guard Self.isShareableFile(file) else { throw LibraryError.unavailable }
        let copy = try LibraryBookShareCopy(source: file, name: fileName, root: root)
        LibraryBookShareCopy.discardClosedCopies(in: root)
        return copy
    }
}

@MainActor
final class LibraryBookShareCopy {
    private static let directoryPrefix = "LeafBookShare-"
    private static var openDirectories: Set<URL> = []
    let url: URL
    private let directory: URL

    fileprivate init(source: URL, name: String, root: URL) throws {
        directory = root.appendingPathComponent(Self.directoryPrefix + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(name, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try FileManager.default.copyItem(at: source, to: url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        Self.openDirectories.insert(directory.standardizedFileURL)
    }

    // The pasteboard may still need the staged file after the share sheet closes.
    func close() { Self.openDirectories.remove(directory.standardizedFileURL) }

    static func discardClosedCopies(in root: URL = FileManager.default.temporaryDirectory) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let entries = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(directoryPrefix), UUID(uuidString: String(name.dropFirst(directoryPrefix.count))) != nil,
                  !openDirectories.contains(entry.standardizedFileURL),
                  let info = try? entry.resourceValues(forKeys: keys),
                  info.isDirectory == true, info.isSymbolicLink != true else { continue }
            try? files.removeItem(at: entry)
        }
    }
}
