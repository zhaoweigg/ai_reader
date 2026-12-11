import Foundation

/// Single latest snapshot per source device in the user's verified private folder.
struct ReadingPlacesRecoveryFiles: Sendable {
    let folder: URL
    private static let prefix = "Leaf Reading Places "
    private static let maximumBytes = 32 * 1_024 * 1_024

    func sourceDevices() throws -> [UUID] {
        try withAccess {
            let folder = try ReadingPlacesRecoveryFolder.verify(folder)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return Set(names.compactMap(Self.sourceDevice)).sorted { $0.uuidString < $1.uuidString }
        }
    }

    func read(device: UUID) throws -> ReadingPlacesRecoveryCopy {
        try withAccess {
            let folder = try ReadingPlacesRecoveryFolder.verify(folder)
            let file = Self.file(for: device, in: folder)
            try requireCurrent(file, in: folder)
            return try coordinate(file) { url in
                try requireCurrent(url, in: folder)
                return try readLatest(device: device, at: url)
            }
        }
    }

    /// Returns the date of the version left in iCloud, including an unchanged existing copy.
    func write(_ copy: ReadingPlacesRecoveryCopy) throws -> Date {
        let copy = try copy.validated(for: copy.device)
        return try withAccess {
            let folder = try ReadingPlacesRecoveryFolder.verify(folder)
            let file = Self.file(for: copy.device, in: folder)
            let savedAt = try coordinate(file, replacing: true) { url in
                let folder = try ReadingPlacesRecoveryFolder.verify(folder)
                guard url.standardizedFileURL == file else { throw ReadingPlacesRecoveryCopy.Failure.invalid }
                let alreadyExists = try exists(copy.device, in: folder)
                if alreadyExists {
                    try requireCurrent(url, in: folder)
                    let current = try readLatest(device: copy.device, at: url)
                    guard copy.revision >= current.revision, copy.resetVersion >= current.resetVersion,
                          current.erasedVisits.isSubset(of: copy.erasedVisits) else {
                        throw ReadingPlacesRecoveryCopy.Failure.stale
                    }
                    if copy.revision == current.revision {
                        guard copy.hasSameJournal(as: current) else { throw ReadingPlacesRecoveryCopy.Failure.stale }
                        try NSFileVersion.removeOtherVersionsOfItem(at: url)
                        return current.savedAt
                    }
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(copy)
                guard data.count <= Self.maximumBytes else { throw ReadingPlacesRecoveryCopy.Failure.invalid }
                try data.write(to: url, options: .atomic)
                if alreadyExists { try NSFileVersion.removeOtherVersionsOfItem(at: url) }
                return copy.savedAt
            }
            // iCloud cannot acknowledge the upload while the file is coordinated for writing.
            // A replacement on local storage alone must not clear a pending deletion.
            var uploaded = file
            uploaded.removeAllCachedResourceValues()
            let resource = try uploaded.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey])
            guard resource.ubiquitousItemIsUploaded == true else {
                throw ReadingPlacesRecoveryCopy.Failure.uploadPending
            }
            return savedAt
        }
    }

    func remove(device: UUID) throws {
        try withAccess {
            let folder = try ReadingPlacesRecoveryFolder.verify(folder)
            guard try exists(device, in: folder) else { return }
            let file = Self.file(for: device, in: folder)
            try coordinate(file, deleting: true) { url in
                let file = try ReadingPlacesRecoveryFolder.verifyExistingFile(url, in: folder)
                try NSFileVersion.removeOtherVersionsOfItem(at: file)
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    private func withAccess<T>(_ access: () throws -> T) throws -> T {
        let opened = folder.startAccessingSecurityScopedResource()
        defer { if opened { folder.stopAccessingSecurityScopedResource() } }
        return try access()
    }

    private static func file(for device: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent(prefix + device.uuidString.lowercased() + ".json")
    }

    private static func sourceDevice(_ name: String) -> UUID? {
        let normalized = name.hasPrefix(".") && name.hasSuffix(".icloud")
            ? String(name.dropFirst().dropLast(7)) : name
        guard normalized.hasPrefix(prefix), normalized.hasSuffix(".json") else { return nil }
        return UUID(uuidString: String(normalized.dropFirst(prefix.count).dropLast(5)))
    }

    private func exists(_ device: UUID, in folder: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { Self.sourceDevice($0) == device }
    }

    private func requireCurrent(_ url: URL, in folder: URL) throws {
        var file: URL
        do {
            file = try ReadingPlacesRecoveryFolder.verifyExistingFile(url, in: folder)
        } catch ReadingPlacesRecoveryFolder.Failure.unavailable {
            // An iCloud placeholder can exist before the logical file URL exposes its metadata.
            // Request a download from the already verified folder, then recheck on retry.
            let privateFolder = try ReadingPlacesRecoveryFolder.verify(folder)
            let candidate = url.standardizedFileURL
            guard candidate.deletingLastPathComponent().path == privateFolder.path,
                  let source = Self.sourceDevice(candidate.lastPathComponent),
                  try exists(source, in: privateFolder) else { throw ReadingPlacesRecoveryCopy.Failure.unavailable }
            try FileManager.default.startDownloadingUbiquitousItem(at: candidate)
            throw ReadingPlacesRecoveryCopy.Failure.downloadPending
        }
        file.removeAllCachedResourceValues()
        let status = try file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        guard status == .current else {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            throw ReadingPlacesRecoveryCopy.Failure.downloadPending
        }
    }

    private func readLatest(device: UUID, at url: URL) throws -> ReadingPlacesRecoveryCopy {
        let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
        let copies = try ([url] + conflicts.map(\.url)).map { version in
            let file = try FileHandle(forReadingFrom: version)
            defer { try? file.close() }
            guard let bytes = try file.read(upToCount: Self.maximumBytes + 1), bytes.count <= Self.maximumBytes else {
                throw ReadingPlacesRecoveryCopy.Failure.invalid
            }
            return try JSONDecoder().decode(ReadingPlacesRecoveryCopy.self, from: bytes)
        }
        return try ReadingPlacesRecoveryCopy.latest(copies, device: device)
    }

    private func coordinate<T>(_ file: URL, replacing: Bool = false, deleting: Bool = false,
                               body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<T, Error> = .failure(ReadingPlacesRecoveryCopy.Failure.unavailable)
        if replacing || deleting {
            coordinator.coordinate(writingItemAt: file, options: deleting ? .forDeleting : .forReplacing, error: &error) { url in
                result = Result { try body(url) }
            }
        } else {
            coordinator.coordinate(readingItemAt: file, options: [], error: &error) { url in
                result = Result { try body(url) }
            }
        }
        if let error { throw error }
        return try result.get()
    }
}
