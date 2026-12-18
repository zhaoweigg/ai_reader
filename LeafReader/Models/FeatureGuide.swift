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
