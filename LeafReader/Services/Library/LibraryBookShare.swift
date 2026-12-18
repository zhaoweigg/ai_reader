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

    func stage(in root: URL = FileManager.default.temporaryDirectory) throws -> LibraryBookShareCopy {
        guard Self.isShareableFile(file) else { throw LibraryError.unavailable }
        return try LibraryBookShareCopy(source: file, name: fileName, root: root)
    }
}

final class LibraryBookShareCopy {
    let url: URL
    private let directory: URL

    fileprivate init(source: URL, name: String, root: URL) throws {
        directory = root.appendingPathComponent("LeafBookShare-\(UUID())", isDirectory: true)
        url = directory.appendingPathComponent(name, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try FileManager.default.copyItem(at: source, to: url)
        } catch {
            remove()
            throw error
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
    deinit { remove() }
}
