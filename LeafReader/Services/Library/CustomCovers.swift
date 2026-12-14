import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Covers the reader chose, one image per book fingerprint. Each choice gets a new
/// versioned name, so a device that still has the previous image never mistakes it for
/// the new one, and iCloud never has to replace a file in place.
struct CustomCoverFiles {
    let directory: URL

    /// The tallest cover kept, in pixels.
    static let maximumHeight: CGFloat = 900
    /// The widest cover kept, so a panorama from Photos cannot grow without bound.
    static let maximumWidth: CGFloat = 1800
    /// The largest image read from a site, Photos or iCloud Drive.
    static let maximumSourceBytes = 25 * 1024 * 1024
    /// The largest prepared cover accepted from iCloud Drive.
    static let maximumStoredBytes = 4 * 1024 * 1024

    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    /// A new name for a fingerprint's next cover.
    static func newName(fingerprint: String) -> String {
        fingerprint + "-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16) + ".jpg"
    }

    /// A name this app wrote for this fingerprint: names from iCloud Drive are checked
    /// before they become file paths.
    static func isValid(_ name: String, fingerprint: String) -> Bool {
        guard name.hasPrefix(fingerprint + "-"), name.hasSuffix(".jpg") else { return false }
        let version = name.dropFirst(fingerprint.count + 1).dropLast(4)
        return fingerprint.count == 64 && fingerprint.allSatisfy(\.isHexDigit)
            && (8...32).contains(version.count) && version.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// The fingerprint a stored name belongs to.
    static func fingerprint(of name: String) -> String? {
        guard name.count > 65 else { return nil }
        let fingerprint = String(name.prefix(64))
        return isValid(name, fingerprint: fingerprint) ? fingerprint : nil
    }

    func removeAll(fingerprint: String, except kept: String? = nil) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name != kept && Self.fingerprint(of: name) == fingerprint {
            try? FileManager.default.removeItem(at: url(name))
        }
    }

    /// Re-encodes a picture as the stored cover: a fresh JPEG with no metadata (no
    /// location, camera or edit history from Photos), upright, at most 900 pixels tall.
    nonisolated static func prepare(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= maximumSourceBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width >= 1, height >= 1
        else { throw CustomCoverError.unreadable }
        // Orientations 5–8 turn the picture on its side.
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(orientation) {
            swap(&width, &height)
        }
        let scale = min(1, maximumHeight / height, maximumWidth / width)
        let longest = max(1, Int((max(width, height) * scale).rounded()))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw CustomCoverError.unreadable }
        // Draw onto an opaque sRGB canvas, so transparency and colour profiles do not travel with it.
        let size = CGSize(width: image.width, height: image.height)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1; format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cgImage = rendered.cgImage else { throw CustomCoverError.unreadable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw CustomCoverError.unreadable }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CustomCoverError.unreadable }
        return output as Data
    }

    /// The pixel size of an image, without decoding it.
    nonisolated static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else { return nil }
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(orientation) {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }

    /// A downloaded cover from iCloud Drive is accepted only as one this app could have stored.
    nonisolated static func isAcceptable(_ url: URL) -> Bool {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= maximumStoredBytes,
              let data = try? Data(contentsOf: url), let pixels = pixelSize(data) else { return false }
        return pixels.height <= maximumHeight + 1 && pixels.width <= maximumWidth + 1
    }
}

enum CustomCoverError: LocalizedError {
    case unreadable, unavailable
    var errorDescription: String? {
        switch self {
        case .unreadable: return "This picture could not be read. Choose another one."
        case .unavailable: return "The cover could not be saved. Your previous cover is kept."
        }
    }
}

extension LibraryStore {
    /// The reader's chosen cover, once its image is on this device.
    func customCoverURL(_ book: Book) -> URL? {
        guard let name = book.coverChoice?.image, CustomCoverFiles.isValid(name, fingerprint: book.fingerprint), let disk else { return nil }
        let url = disk.customCoversDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The book has a chosen cover, even one whose image has not arrived from iCloud Drive yet.
    func hasCustomCover(_ book: Book) -> Bool { book.coverChoice?.image != nil }

    /// The book file's own art (a PDF's first page counts) was read and can be shown.
    func hasOriginalArt(_ book: Book) -> Bool {
        guard let url = originalCoverURL(book), FileManager.default.fileExists(atPath: url.path) else { return false }
        return UIImage(contentsOfFile: url.path) != nil
    }

    /// Whatever cover shows now can be drawn: a chosen one or the file's own.
    func hasArtwork(_ book: Book) -> Bool {
        if let url = customCoverURL(book), UIImage(contentsOfFile: url.path) != nil { return true }
        return hasOriginalArt(book)
    }

    /// Saves a picture as the book's cover. The book's file and own art are left as they
    /// are. On any failure the previous cover stays.
    func setCustomCover(_ id: UUID, image data: Data, source: String) async throws {
        guard let disk, let book = book(id) else { throw CustomCoverError.unavailable }
        let prepared = try await Task.detached(priority: .userInitiated) { try CustomCoverFiles.prepare(data) }.value
        guard let current = self.book(id), current.fingerprint == book.fingerprint else { throw CustomCoverError.unavailable }
        let files = CustomCoverFiles(directory: disk.customCoversDirectory)
        let name = CustomCoverFiles.newName(fingerprint: book.fingerprint)
        do {
            try FileManager.default.createDirectory(at: disk.customCoversDirectory, withIntermediateDirectories: true)
            try prepared.write(to: files.url(name), options: .atomic)
        } catch { throw CustomCoverError.unavailable }
        do { try saveChange(id) { $0.coverChoice = BookCoverChoice(image: name, source: source, updatedAt: Date()) } }
        catch {
            // The library could not be saved: forget the new image and keep the old cover.
            try? FileManager.default.removeItem(at: files.url(name))
            throw CustomCoverError.unavailable
        }
        files.removeAll(fingerprint: book.fingerprint, except: name)
    }

    /// Goes back to the book's own art, or to Leaf's placeholder when the file has none.
    /// The reset is dated, so iCloud sync carries it to the other devices.
    func resetCover(_ id: UUID) throws {
        guard let book = book(id), book.coverChoice?.image != nil else { return }
        try saveChange(id) { $0.coverChoice = BookCoverChoice(image: nil, source: nil, updatedAt: Date()) }
        if let disk { CustomCoverFiles(directory: disk.customCoversDirectory).removeAll(fingerprint: book.fingerprint) }
    }

    /// Deletes chosen-cover images no book refers to any more: replaced, reset or removed elsewhere.
    func removeUnusedCustomCovers() {
        guard let disk else { return }
        let directory = disk.customCoversDirectory
        let kept = Set(books.compactMap { $0.coverChoice?.image })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !kept.contains(name) {
            guard CustomCoverFiles.fingerprint(of: name) != nil else { continue }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
