import Compression
import CoreLocation
import Foundation

/// Place names follow the preferred language even when the app shell falls back to English.
struct OfflineMapLanguage {
    let locale: Locale

    static var preferred: Self {
        Self(locale: Locale.preferredLanguages.first.map { Locale(identifier: $0) } ?? .current)
    }

    func text(_ english: String, _ simplified: String, _ traditional: String) -> String {
        guard locale.language.languageCode?.identifier == "zh" else { return english }
        return locale.language.script?.identifier == "Hant" ? traditional : simplified
    }
}

/// The bundled place names: GeoNames towns (population 500 and up, and seats of local
/// government) and the neighbourhoods GeoNames records inside them; away from the towns,
/// smaller settlements and national parks and reserves; and which region and country each
/// 0.05° cell is in. Chinese names are from Wikidata. The file is cut into 5° tiles, each
/// compressed on its own, so a lookup opens only the tiles around one point. Built by
/// `scripts/make_place_names.py`.
final class PlaceNameData: @unchecked Sendable {
    struct Place: Equatable {
        enum Kind: UInt8 {
            case town = 0, neighbourhood = 1
            /// Fewer than 500 people, or an unknown number, away from every town.
            case settlement = 2
            /// A circle inside a national park or reserve; a large one has several.
            case park = 3
        }
        let latitude: Double
        let longitude: Double
        /// How many people live there. For a park, how far its circle reaches, in metres.
        let population: Int
        let kind: Kind
        /// ISO 3166-1 alpha-2.
        let country: String
        let english: String
        let simplifiedChinese: String
        let traditionalChinese: String
        /// The first-level division in English, such as "Washington"; empty when unknown.
        let region: String

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

        func name(in locale: Locale) -> String {
            let simplified = simplifiedChinese.isEmpty ? (traditionalChinese.isEmpty ? english : traditionalChinese) : simplifiedChinese
            let traditional = traditionalChinese.isEmpty ? simplified : traditionalChinese
            return OfflineMapLanguage(locale: locale).text(english, simplified, traditional)
        }
    }

    /// The region and country a point is in; the region is empty when unknown.
    struct Region: Equatable {
        let country: String
        let name: String
    }

    private struct Tile {
        var places: [Place] = []
        var regions: [Region?] = []
        /// An index into `regions` for each cell, south to north and west to east; empty when
        /// the whole tile is in the first.
        var cells: [UInt8] = []
    }

    static let tileDegrees = 5.0
    private static let cellsPerTile = 100
    private static let columns = 72
    static let bundled = PlaceNameData(url: Bundle.main.url(forResource: "places", withExtension: "bin", subdirectory: "Places"))

    private let data: Data
    private var directory: [Int: (offset: Int, compressed: Int, raw: Int)] = [:]
    private var cache: [Int: Tile] = [:]
    private let lock = NSLock()

    /// How many tiles the file has; zero when it is missing or unreadable.
    var tileCount: Int { directory.count }

    init(url: URL?) {
        data = url.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data()
        var reader = ByteReader(Array(data.prefix(16)))
        guard data.count >= 12, reader.bytes(8) == Array("LEAFPLC1".utf8) else { return }
        let count = Int(reader.uint32())
        let entries = 12 + count * 16
        guard data.count >= entries else { return }
        var table = ByteReader(Array(data[12..<entries]))
        for _ in 0..<count {
            let key = Int(table.uint32())
            let offset = Int(table.uint32()), compressed = Int(table.uint32()), raw = Int(table.uint32())
            guard offset >= entries, offset + compressed <= data.count else { continue }
            directory[key] = (offset, compressed, raw)
        }
    }

    /// The places within `metres` of `coordinate`, nearest first, with their distances.
    func places(near coordinate: CLLocationCoordinate2D, within metres: Double) -> [(place: Place, distance: Double)] {
        let latitudeSpan = metres / 111_195
        let longitudeSpan = metres / max(1_000, 111_195 * cos(coordinate.latitude * .pi / 180))
        let south = max(-90, coordinate.latitude - latitudeSpan), north = min(89.999, coordinate.latitude + latitudeSpan)
        let rows = Int(((south + 90) / Self.tileDegrees).rounded(.down))...Int(((north + 90) / Self.tileDegrees).rounded(.down))
        let wraps = longitudeSpan >= 180
        let west = coordinate.longitude - (wraps ? 180 : longitudeSpan), east = coordinate.longitude + (wraps ? 180 - 1e-9 : longitudeSpan)
        var keys = Set<Int>()
        for row in rows {
            var column = Int(((west + 180) / Self.tileDegrees).rounded(.down))
            let last = Int(((east + 180) / Self.tileDegrees).rounded(.down))
            while column <= last {
                keys.insert(row * Self.columns + ((column % Self.columns) + Self.columns) % Self.columns)
                column += 1
            }
        }
        return keys.flatMap { tile($0).places }
            .map { ($0, OfflinePlaceNamer.distance(coordinate, $0.coordinate)) }
            .filter { $0.1 <= metres }
            .sorted { $0.1 < $1.1 }
    }

    /// The region and country at `coordinate`, or nil far out at sea.
    func region(at coordinate: CLLocationCoordinate2D) -> Region? {
        let latitude = min(max(coordinate.latitude + 90, 0), 179.999_99) / Self.tileDegrees
        let longitude = (coordinate.longitude + 540).truncatingRemainder(dividingBy: 360) / Self.tileDegrees
        let row = Int(latitude), column = min(Int(longitude), Self.columns - 1)
        let tile = tile(row * Self.columns + column)
        guard !tile.cells.isEmpty else { return tile.regions.first ?? nil }
        func cell(_ position: Double, _ whole: Int) -> Int {
            min(Self.cellsPerTile - 1, Int((position - Double(whole)) * Double(Self.cellsPerTile)))
        }
        let index = Int(tile.cells[cell(latitude, row) * Self.cellsPerTile + cell(longitude, column)])
        return index < tile.regions.count ? tile.regions[index] : nil
    }

    private func tile(_ key: Int) -> Tile {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        guard let entry = directory[key], entry.raw > 0 else { return Tile() }
        var raw = [UInt8](repeating: 0, count: entry.raw)
        let written = data.withUnsafeBytes { source -> Int in
            guard let base = source.baseAddress else { return 0 }
            return raw.withUnsafeMutableBytes { target in
                compression_decode_buffer(target.baseAddress!.assumingMemoryBound(to: UInt8.self), entry.raw,
                                          base.advanced(by: entry.offset).assumingMemoryBound(to: UInt8.self), entry.compressed,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        let tile = written == entry.raw ? Self.parse(raw) : Tile()
        cache[key] = tile
        return tile
    }

    /// A tile: its strings (length-prefixed UTF-8, the first one empty), then its places, then
    /// its regions and the cells they cover.
    private static func parse(_ raw: [UInt8]) -> Tile {
        var reader = ByteReader(raw)
        let stringCount = Int(reader.uint32())
        var strings: [String] = []
        strings.reserveCapacity(stringCount)
        for _ in 0..<stringCount {
            let length = Int(reader.uint16())
            guard let bytes = reader.bytes(length) else { return Tile() }
            strings.append(String(decoding: bytes, as: UTF8.self))
        }
        let count = Int(reader.uint32())
        var places: [Place] = []
        places.reserveCapacity(count)
        func string(_ index: UInt32) -> String { Int(index) < strings.count ? strings[Int(index)] : "" }
        for _ in 0..<count {
            let latitude = Double(Int32(bitPattern: reader.uint32())) / 100_000
            let longitude = Double(Int32(bitPattern: reader.uint32())) / 100_000
            let population = Int(reader.uint32())
            let kind = Place.Kind(rawValue: reader.uint8()) ?? .town
            let country = String(decoding: reader.bytes(2) ?? [], as: UTF8.self)
            _ = reader.uint8()
            let english = string(reader.uint32()), simplified = string(reader.uint32())
            let traditional = string(reader.uint32()), region = string(reader.uint32())
            guard !reader.isPastEnd else { return Tile(places: places) }
            places.append(Place(latitude: latitude, longitude: longitude, population: population, kind: kind, country: country,
                                english: english, simplifiedChinese: simplified, traditionalChinese: traditional, region: region))
        }
        var tile = Tile(places: places)
        for _ in 0..<Int(reader.uint8()) {
            let country = String(decoding: reader.bytes(2) ?? [], as: UTF8.self), region = string(reader.uint32())
            tile.regions.append(country == "--" ? nil : Region(country: country, name: region))
        }
        if tile.regions.count > 1 { tile.cells = reader.bytes(cellsPerTile * cellsPerTile) ?? [] }
        return reader.isPastEnd ? Tile(places: places) : tile
    }

    private struct ByteReader {
        let bytes: [UInt8]
        var index = 0
        private(set) var isPastEnd = false
        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func bytes(_ count: Int) -> [UInt8]? {
            guard count >= 0, index + count <= bytes.count else { isPastEnd = true; return nil }
            defer { index += count }
            return Array(bytes[index..<index + count])
        }
        mutating func uint8() -> UInt8 { UInt8(integer(1)) }
        mutating func uint16() -> UInt16 { UInt16(integer(2)) }
        mutating func uint32() -> UInt32 { integer(4) }
        /// Little-endian; zero past the end.
        private mutating func integer(_ count: Int) -> UInt32 {
            guard index + count <= bytes.count else { isPastEnd = true; return 0 }
            defer { index += count }
            return (0..<count).reduce(0) { $0 | UInt32(bytes[index + $1]) << (8 * $1) }
        }
    }
}

/// Names an area on the device from the bundled place names. Only this file's data is
/// consulted: no coordinate is sent to Apple or anyone else.
///
/// An area is named after the town it is in, and after the neighbourhood too when the
/// area is small enough to sit in one. A city- or region-sized area, as approximate
/// location gives, is named after a town large enough to stand for it. Outside every town
/// it is named after the settlement or park it is in, and failing that as near a town.
enum OfflinePlaceNamer {
    /// How far a town of this population reaches from its centre, in metres.
    static func reach(population: Int) -> Double {
        min(25_000, max(1_000, 1_500 * pow(Double(max(population, 500)) / 1_000, 0.4)))
    }

    /// How far from its centre a visit still counts as in the town: well past its reach, since
    /// towns spread unevenly and calling people "near" their own town is the worse mistake.
    static func limit(population: Int) -> Double { min(30_000, 1.5 * reach(population: population) + 5_000) }
    /// The farthest town an area can be "near".
    static let nearLimit = 300_000.0

    static func label(for coordinate: CLLocationCoordinate2D, uncertainty: CLLocationAccuracy,
                      locale: Locale = OfflineMapLanguage.preferred.locale, data: PlaceNameData = .bundled) -> AreaLabel? {
        guard CLLocationCoordinate2DIsValid(coordinate), uncertainty.isFinite, uncertainty >= 0 else { return nil }
        let nearby = data.places(near: coordinate, within: 60_000 + uncertainty)
        let towns = nearby.filter { $0.place.kind == .town }
        func isInside(_ town: (place: PlaceNameData.Place, distance: Double)) -> Bool {
            town.distance - uncertainty <= limit(population: town.place.population)
        }
        if let town = town(among: towns, uncertainty: uncertainty) {
            let label = label(in: town.place, uncertainty: uncertainty, nearby: nearby, towns: towns, locale: locale)
            // Standing in one of its neighbourhoods is being in the town, however far its centre.
            if isInside(town) || label.neighbourhood != nil { return label }
        }
        // A city-sized area can be in a smaller town than the known one it is far from. A
        // region holds many, and none of them stands for it.
        if uncertainty < 20_000, let town = town(among: towns.filter(isInside), uncertainty: 0) {
            return label(in: town.place, uncertainty: uncertainty, nearby: nearby, towns: towns, locale: locale)
        }
        return remoteLabel(for: coordinate, uncertainty: uncertainty, nearby: nearby, towns: towns, locale: locale, data: data)
    }

    private static func label(in found: PlaceNameData.Place, uncertainty: Double, nearby: [(place: PlaceNameData.Place, distance: Double)],
                              towns: [(place: PlaceNameData.Place, distance: Double)], locale: Locale) -> AreaLabel {
        var town = found
        var neighbourhood: String?
        // A ward or district inside a far larger city (Chūō in Tokyo, White Center by Seattle)
        // is a part of that city.
        if let host = towns.filter({ $0.place.population >= 10 * town.population
                                      && distance(town.coordinate, $0.place.coordinate) <= reach(population: $0.place.population) * 0.6 })
            .max(by: { $0.place.population < $1.place.population })?.place {
            if uncertainty <= 2_000 { neighbourhood = town.name(in: locale) }
            town = host
        }
        if uncertainty <= 1_000, let section = nearby.first(where: { $0.place.kind == .neighbourhood && $0.distance <= 1_500 }),
           section.place.country == town.country, !section.place.english.localizedCaseInsensitiveContains(town.english),
           distance(section.place.coordinate, town.coordinate) <= reach(population: town.population) * 1.5 {
            neighbourhood = section.place.name(in: locale)
        }
        return AreaLabel(neighbourhood: neighbourhood, city: town.name(in: locale), region: town.region.isEmpty ? nil : town.region,
                         country: locale.localizedString(forRegionCode: town.country) ?? town.country, countryCode: town.country)
    }

    /// A name for an area outside every town. None of these is a city.
    private static func remoteLabel(for coordinate: CLLocationCoordinate2D, uncertainty: Double,
                                    nearby: [(place: PlaceNameData.Place, distance: Double)], towns: [(place: PlaceNameData.Place, distance: Double)],
                                    locale: Locale, data: PlaceNameData) -> AreaLabel? {
        let here = data.region(at: coordinate)
        func label(_ place: PlaceNameData.Place, in region: PlaceNameData.Region?, neighbourhood: String? = nil, spot: String? = nil, near: String? = nil) -> AreaLabel {
            let region = region ?? PlaceNameData.Region(country: place.country, name: place.region)
            return AreaLabel(neighbourhood: neighbourhood, region: region.name.isEmpty ? nil : region.name,
                             country: locale.localizedString(forRegionCode: region.country) ?? region.country, countryCode: region.country,
                             spot: spot, near: near)
        }
        let settlement = uncertainty > 2_000 ? nil : nearby.first { $0.place.kind == .settlement && $0.distance <= 2_500 + uncertainty }?.place
        // The park it is deepest inside, on this side of a border.
        let park = nearby.filter {
            $0.place.kind == .park && $0.distance <= Double($0.place.population) && here?.country == $0.place.country
                && (uncertainty <= 2_000 || uncertainty <= Double($0.place.population))
        }.min { $0.distance / Double($0.place.population) < $1.distance / Double($1.place.population) }?.place
        if let park { return label(park, in: here, neighbourhood: settlement?.name(in: locale), spot: park.name(in: locale)) }
        if let settlement { return label(settlement, in: nil, spot: settlement.name(in: locale)) }

        // The nearest town, as far as `nearLimit`; one across a border gives way to one in the
        // area's own country unless that is more than twice as far.
        var around = towns
        for metres in [150_000, nearLimit] where around.isEmpty {
            around = data.places(near: coordinate, within: metres).filter { $0.place.kind == .town }
        }
        guard var town = known(around, uncertainty: uncertainty).first else { return nil }
        if let here, town.place.country != here.country {
            let farther = data.places(near: coordinate, within: min(nearLimit, 2 * town.distance)).filter { $0.place.kind == .town }
            if let own = farther.first(where: { $0.place.country == here.country }) { (town, around) = (own, farther) }
        }
        // A far larger town that is hardly farther says more: Alice Springs, not its outskirts.
        let nearest = town
        town = around.filter { $0.distance <= 1.25 * nearest.distance && $0.place.country == nearest.place.country
            && $0.place.population >= 10 * max(500, nearest.place.population) }
            .max { $0.place.population < $1.place.population } ?? nearest
        let name = town.place.name(in: locale)
        // The area's own region and country, which may not be the town's.
        return label(town.place, in: here, near: OfflineMapLanguage(locale: locale).text("Near \(name)", "\(name)附近", "\(name)附近"))
    }

    private static func town(among towns: [(place: PlaceNameData.Place, distance: Double)], uncertainty: Double) -> (place: PlaceNameData.Place, distance: Double)? {
        // The town whose reach the area is deepest inside.
        known(towns, uncertainty: uncertainty)
            .min { $0.distance / reach(population: $0.place.population) < $1.distance / reach(population: $1.place.population) }
    }

    /// A wide area (approximate location gives one) is named after a town big enough to be
    /// known across it: 10,000 people for a city-sized area, 100,000 for a region.
    private static func known(_ towns: [(place: PlaceNameData.Place, distance: Double)], uncertainty: Double) -> [(place: PlaceNameData.Place, distance: Double)] {
        let smallest = uncertainty >= 20_000 ? 100_000 : uncertainty > 2_000 ? 10_000 : 0
        let known = towns.filter { $0.place.population >= smallest }
        return known.isEmpty ? towns : known
    }

    static func distance(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> Double {
        let radians = Double.pi / 180
        let latitude = (rhs.latitude - lhs.latitude) * radians / 2
        let longitude = (rhs.longitude - lhs.longitude) * radians / 2
        let haversine = pow(sin(latitude), 2) + cos(lhs.latitude * radians) * cos(rhs.latitude * radians) * pow(sin(longitude), 2)
        return 12_742_000 * asin(sqrt(min(1, haversine)))
    }
}
