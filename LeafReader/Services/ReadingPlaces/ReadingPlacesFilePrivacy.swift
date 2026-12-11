import Foundation

/// Checks a destination immediately before each recovery read, write or deletion.
/// The caller holds access to the user-selected folder throughout the operation.
enum ReadingPlacesRecoveryFolder {
    struct Metadata {
        var isDirectory: Bool?
        var isRegularFile: Bool?
        var isSymbolicLink: Bool?
        var isUbiquitous: Bool?
        var isShared: Bool?
        var hasSharingRole = false
    }

    enum Failure: Error, Equatable {
        case notICloudDrive
        case shared
        case unverified
        case unavailable
    }

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        .isUbiquitousItemKey, .ubiquitousItemIsSharedKey, .ubiquitousSharedItemCurrentUserRoleKey,
    ]

    @discardableResult
    static func verify(_ folder: URL, metadata: (URL) throws -> Metadata = readMetadata) throws -> URL {
        guard folder.isFileURL else { throw Failure.notICloudDrive }
        let folder = folder.standardizedFileURL
        let selected = try read(folder, using: metadata)
        guard let isUbiquitous = selected.isUbiquitous else { throw Failure.unverified }
        guard isUbiquitous else { throw Failure.notICloudDrive }
        try verifyPrivateDirectory(selected)

        // An individually unshared folder can still inherit sharing from an ancestor, so every
        // folder above it that the system describes must be private too. On a real device an
        // app can look only at the folder the reader chose and what is inside it: the folders
        // above cannot be read at all. The walk ends there instead of refusing every folder.
        var child = folder
        while child.path != "/" {
            let parent = child.deletingLastPathComponent()
            guard parent.path != child.path else { throw Failure.unverified }
            guard let item = try? metadata(parent) else { return folder }
            try verifySharingFields(item)
            guard let isUbiquitous = item.isUbiquitous else { return folder }
            if !isUbiquitous { return folder }
            try verifyPrivateDirectory(item)
            child = parent
        }
        throw Failure.unverified
    }

    /// What the system says about a destination, shown when a copy cannot be kept so the
    /// reason can be read off the screen. Flags only: no names and no paths.
    static func report(_ folder: URL, metadata: (URL) throws -> Metadata = readMetadata) -> String {
        func flag(_ value: Bool?) -> String { value.map { $0 ? "yes" : "no" } ?? "unknown" }
        func line(_ label: String, _ url: URL) -> String {
            do {
                let item = try metadata(url)
                return "\(label): folder \(flag(item.isDirectory)), link \(flag(item.isSymbolicLink)), iCloud \(flag(item.isUbiquitous)), shared \(flag(item.isShared)), role \(flag(item.hasSharingRole))"
            } catch {
                let error = error as NSError
                return "\(label): unreadable (\(error.domain) \(error.code))"
            }
        }
        let folder = folder.standardizedFileURL
        return line("chosen", folder) + "; " + line("above", folder.deletingLastPathComponent())
    }

    /// A recovery copy can be individually shared even if its parent is private.
    @discardableResult
    static func verifyExistingFile(_ file: URL, in folder: URL,
                                   metadata: (URL) throws -> Metadata = readMetadata) throws -> URL {
        let verifiedFolder = try verify(folder, metadata: metadata)
        guard file.isFileURL else { throw Failure.unverified }
        let file = file.standardizedFileURL
        guard file.deletingLastPathComponent().path == verifiedFolder.path else { throw Failure.unverified }
        let item = try read(file, using: metadata)
        try verifySharingFields(item)
        guard item.isRegularFile == true, item.isSymbolicLink == false,
              item.isUbiquitous == true, item.isShared == false else { throw Failure.unverified }
        return file
    }

    private static func verifyPrivateDirectory(_ item: Metadata) throws {
        try verifySharingFields(item)
        guard item.isDirectory == true, item.isSymbolicLink == false, item.isShared == false else {
            throw Failure.unverified
        }
    }

    private static func verifySharingFields(_ item: Metadata) throws {
        guard item.isShared != true, !item.hasSharingRole else { throw Failure.shared }
    }

    private static func read(_ url: URL, using metadata: (URL) throws -> Metadata) throws -> Metadata {
        do { return try metadata(url) }
        catch { throw Failure.unavailable }
    }

    private static func readMetadata(_ url: URL) throws -> Metadata {
        // Discard cached values so a folder that became shared is checked again.
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: keys)
        return Metadata(isDirectory: values.isDirectory, isRegularFile: values.isRegularFile,
                        isSymbolicLink: values.isSymbolicLink, isUbiquitous: values.isUbiquitousItem,
                        isShared: values.ubiquitousItemIsShared,
                        hasSharingRole: values.ubiquitousSharedItemCurrentUserRole != nil)
    }
}

enum ReadingPlacesBackupExclusion {
    enum Failure: Error { case invalidDirectory, flagNotSet }

    /// Excluding the directory also covers the journal and its atomic replacements.
    static func excludeDirectory(_ directory: URL) throws {
        guard directory.isFileURL else { throw Failure.invalidDirectory }
        var directory = directory.standardizedFileURL
        directory.removeAllCachedResourceValues()
        let type = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard type.isDirectory == true, type.isSymbolicLink == false else { throw Failure.invalidDirectory }
        let current = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        if current.isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        directory.removeAllCachedResourceValues()
        guard try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw Failure.flagNotSet
        }
    }
}
