import Foundation

struct FeatureGuideVersion: Comparable, Decodable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                  part.count == 1 || part.first != "0" else { return nil }
            return Int(part)
        }
        guard parts.count == 3, numbers.count == 3 else { return nil }
        (major, minor, patch) = (numbers[0], numbers[1], numbers[2])
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let version = Self(value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid guide version: \(value)")
        }
        self = version
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }
}

enum FeatureGuideDestination: String, CaseIterable, Decodable, Hashable {
    case iCloud, places, history, floatingButton, ai, nyt, websiteLog, visitsKeptApart, goals

    enum Presentation {
        case push, sheet
    }

    var presentation: Presentation { self == .goals ? .sheet : .push }
}

enum FeatureGuideHelp: String, CaseIterable {
    case iCloud = "sync.icloud"
    case places = "places.setup"
    case history = "history.recording"
    case ai = "ai.settings"

    var entryID: String { rawValue }

    var destination: FeatureGuideDestination {
        switch self {
        case .iCloud: .iCloud
        case .places: .places
        case .history: .history
        case .ai: .ai
        }
    }
}

struct FeatureGuideManifest: Decodable {
    let schemaVersion: Int
    let overviewArea: String
    let groups: [Group]
    let areas: [Area]

    struct Group: Decodable, Identifiable {
        let id: String
        let name: String
        let areas: [String]
    }

    struct Area: Decodable, Identifiable {
        let id: String
        let name: String
        let file: String
    }
}

struct FeatureGuideAreaFile: Decodable {
    let area: String
    let entries: [FeatureGuideEntry]
}

struct FeatureGuideEntry: Decodable, Identifiable {
    let id: String
    let area: String
    let copy: [String: Copy]
    let controls: [String]
    let searchWords: [String: [String]]
    let firstVersion: FeatureGuideVersion?
    let canonicalFeatureID: String?
    let destination: FeatureGuideDestination?
    let related: [String]

    let english: Copy

    struct Copy: Decodable {
        let title: String
        let summary: [String]
        let `where`: [Line]
        let `default`: [Line]
        let limits: [Line]
        let sent: [Line]?
        let kept: [Line]
        let since: [Line]
        let moreDetail: [Detail]?
    }

    struct Line: Decodable, Equatable {
        let label: String
        let value: String
    }

    enum Detail: Decodable, Equatable {
        case paragraph(String)
        case stack(heading: String, values: [Line])

        private enum CodingKeys: String, CodingKey {
            case kind, text, heading, values
        }

        private enum Kind: String, Decodable {
            case paragraph, stack
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            switch try container.decode(Kind.self, forKey: .kind) {
            case .paragraph:
                self = .paragraph(try container.decode(String.self, forKey: .text))
            case .stack:
                self = .stack(
                    heading: try container.decode(String.self, forKey: .heading),
                    values: try container.decode([Line].self, forKey: .values)
                )
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, area, copy, controls, searchWords, firstVersion, canonicalFeatureID, destination, related
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        area = try container.decode(String.self, forKey: .area)
        copy = try container.decode([String: Copy].self, forKey: .copy)
        guard copy.count == 1, let english = copy["en"] else {
            throw DecodingError.dataCorruptedError(forKey: .copy, in: container, debugDescription: "Expected English guide copy")
        }
        self.english = english
        controls = try container.decode([String].self, forKey: .controls)
        searchWords = try container.decode([String: [String]].self, forKey: .searchWords)
        firstVersion = try container.decode(FeatureGuideVersion?.self, forKey: .firstVersion)
        canonicalFeatureID = try container.decodeIfPresent(String.self, forKey: .canonicalFeatureID)
        destination = try container.decodeIfPresent(FeatureGuideDestination.self, forKey: .destination)
        related = try container.decode([String].self, forKey: .related)
    }
}

struct FeatureGuideCatalog {
    let manifest: FeatureGuideManifest
    let orderedAreas: [FeatureGuideManifest.Area]
    let entries: [FeatureGuideEntry]
    private let byID: [String: FeatureGuideEntry]
    private let byArea: [String: [FeatureGuideEntry]]

    static let bundled = Result { try load(from: Bundle.main) }

    enum LoadError: LocalizedError {
        case invalid(field: String, reason: String)

        var errorDescription: String? {
            switch self {
            case let .invalid(field, reason): "\(field): \(reason)"
            }
        }
    }

    static func load(from bundle: Bundle) throws -> Self {
        guard let root = bundle.resourceURL?.appendingPathComponent("FeatureGuide", isDirectory: true),
              let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                .flatMap(FeatureGuideVersion.init) else {
            throw LoadError.invalid(field: "bundle", reason: "Expected a resource directory and numeric app version")
        }
        return try load(from: root, appVersion: version)
    }

    static func load(from directory: URL, appVersion: FeatureGuideVersion) throws -> Self {
        guard directory.isFileURL else {
            throw LoadError.invalid(field: "directory", reason: "Expected a local file URL")
        }
        let manifest = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        return try decode(manifest: manifest, appVersion: appVersion) { filename in
            try Data(contentsOf: directory.appendingPathComponent(filename))
        }
    }

    static func decode(
        manifest data: Data,
        appVersion: FeatureGuideVersion,
        areaData: (String) throws -> Data
    ) throws -> Self {
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(FeatureGuideManifest.self, from: data)
        guard manifest.schemaVersion == 1 else {
            throw LoadError.invalid(field: "manifest.schemaVersion", reason: "Unsupported schema version")
        }

        let areaIDs = manifest.areas.map(\.id)
        let groupIDs = manifest.groups.map(\.id)
        let orderedIDs = [manifest.overviewArea] + manifest.groups.flatMap(\.areas)
        let filenames = manifest.areas.map(\.file)
        guard Set(areaIDs).count == areaIDs.count,
              Set(groupIDs).count == groupIDs.count,
              Set(filenames).count == filenames.count,
              Set(orderedIDs) == Set(areaIDs), orderedIDs.count == areaIDs.count,
              manifest.groups.allSatisfy({ !$0.areas.isEmpty && isText($0.name) }),
              manifest.areas.allSatisfy({ isText($0.name) }) else {
            throw LoadError.invalid(field: "manifest.areas", reason: "Expected distinct areas, files and groups, with each area assigned once")
        }
        let areasByID = Dictionary(uniqueKeysWithValues: manifest.areas.map { ($0.id, $0) })
        let orderedAreas = orderedIDs.compactMap { areasByID[$0] }
        var entries: [FeatureGuideEntry] = []
        var byID: [String: FeatureGuideEntry] = [:]
        var byArea: [String: [FeatureGuideEntry]] = [:]

        for area in orderedAreas {
            guard area.file != "manifest.json",
                  area.file.range(of: #"\A[a-z0-9]+(?:-[a-z0-9]+)*\.json\z"#, options: .regularExpression) != nil else {
                throw LoadError.invalid(field: "\(area.id).file", reason: "Expected a plain area JSON filename")
            }
            let file = try decoder.decode(FeatureGuideAreaFile.self, from: areaData(area.file))
            guard file.area == area.id, !file.entries.isEmpty else {
                throw LoadError.invalid(field: "\(area.id).entries", reason: "Expected entries from the manifest area")
            }
            for entry in file.entries {
                guard byID[entry.id] == nil else {
                    throw LoadError.invalid(field: "\(entry.id).id", reason: "Duplicate entry ID")
                }
                try validate(entry, area: area.id, appVersion: appVersion)
                byID[entry.id] = entry
                entries.append(entry)
            }
            byArea[area.id] = file.entries
        }

        for entry in entries {
            guard Set(entry.related).count == entry.related.count,
                  entry.related.allSatisfy({ $0 != entry.id && byID[$0] != nil }) else {
                throw LoadError.invalid(field: "\(entry.id).related", reason: "Expected distinct links to existing entries")
            }
            if let id = entry.canonicalFeatureID {
                guard id != entry.id, let canonical = byID[id], canonical.canonicalFeatureID == nil,
                      let version = canonical.firstVersion, entry.firstVersion == nil || entry.firstVersion == version else {
                    throw LoadError.invalid(field: "\(entry.id).canonicalFeatureID", reason: "Expected a direct link to the same feature’s versioned canonical entry")
                }
            }
        }
        for help in FeatureGuideHelp.allCases where byID[help.entryID]?.destination != help.destination {
            throw LoadError.invalid(field: "\(help.entryID).destination", reason: "Missing or mismatched canonical help entry")
        }
        return Self(manifest: manifest, orderedAreas: orderedAreas, entries: entries, byID: byID, byArea: byArea)
    }

    func entry(id: String) -> FeatureGuideEntry? { byID[id] }

    func entries(in area: String) -> [FeatureGuideEntry] { byArea[area] ?? [] }

    var newEntries: [FeatureGuideEntry] {
        let candidates = entries.enumerated().compactMap { index, entry in
            entry.canonicalFeatureID == nil
                ? entry.firstVersion.map { (index: index, entry: entry, version: $0) }
                : nil
        }
        return candidates.sorted {
            $0.version == $1.version ? $0.index < $1.index : $0.version > $1.version
        }.prefix(3).map(\.entry)
    }

    private static func validate(_ entry: FeatureGuideEntry, area: String, appVersion: FeatureGuideVersion) throws {
        guard entry.area == area,
              entry.id.range(of: #"\A[a-z][a-z0-9]*(?:[.-][a-z0-9]+)*\z"#, options: .regularExpression) != nil else {
            throw LoadError.invalid(field: "\(entry.id).area", reason: "Expected a valid ID in area \(area)")
        }
        guard Set(entry.searchWords.keys) == ["en", "zh-Hans"],
              entry.searchWords.values.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isText) }),
              entry.controls.allSatisfy(isText) else {
            throw LoadError.invalid(field: "\(entry.id).searchWords", reason: "Expected English and Simplified Chinese keywords and valid control labels")
        }
        if let version = entry.firstVersion, version > appVersion {
            throw LoadError.invalid(field: "\(entry.id).firstVersion", reason: "Newer than app version \(appVersion)")
        }
        let copy = entry.english
        guard isText(copy.title), (1...2).contains(copy.summary.count), copy.summary.allSatisfy(isText),
              [copy.where, copy.default, copy.limits, copy.kept, copy.since].allSatisfy(validLines),
              copy.sent.map(validLines) ?? true else {
            throw LoadError.invalid(field: "\(entry.id).copy.en", reason: "Missing title, summary or visible lines")
        }
        for detail in copy.moreDetail ?? [] {
            let valid: Bool
            switch detail {
            case .paragraph(let text): valid = isText(text)
            case .stack(let heading, let values): valid = isText(heading) && validLines(values)
            }
            guard valid else {
                throw LoadError.invalid(field: "\(entry.id).copy.en.moreDetail", reason: "Expected a paragraph or labeled values")
            }
        }
    }

    private static func isText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func validLines(_ lines: [FeatureGuideEntry.Line]) -> Bool {
        !lines.isEmpty && lines.allSatisfy { isText($0.label) && isText($0.value) }
    }
}
