import CoreLocation
import Foundation

/// Atlas labels follow the preferred language even when the app shell falls back to English.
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

struct OfflineMapNames: Decodable {
    let english: String
    let simplifiedChinese: String
    let traditionalChinese: String

    init(from decoder: Decoder) throws {
        var names = try decoder.unkeyedContainer()
        english = try names.decode(String.self)
        simplifiedChinese = try names.decode(String.self)
        traditionalChinese = try names.decode(String.self)
    }

    func display(in locale: Locale) -> String {
        OfflineMapLanguage(locale: locale).text(english,
            simplifiedChinese.isEmpty ? english : simplifiedChinese,
            traditionalChinese.isEmpty ? english : traditionalChinese)
    }
}

struct OfflineMapAtlas: Decodable {
    struct Country: Decodable {
        let code: String
        let names: OfflineMapNames
        let polygons: [Polygon]

        private enum CodingKeys: String, CodingKey { case code, names, polygons }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            code = try values.decode(String.self, forKey: .code)
            names = try values.decode(OfflineMapNames.self, forKey: .names)
            let packed = try values.decode([[[Int]]].self, forKey: .polygons)
            polygons = packed.compactMap(Polygon.init)
        }
    }

    struct Polygon {
        let rings: [[CLLocationCoordinate2D]]
        private let longitude: ClosedRange<Double>
        private let latitude: ClosedRange<Double>

        init?(_ packed: [[Int]]) {
            rings = packed.map { ring in
                stride(from: 0, to: ring.count - 1, by: 2).map { index in
                    CLLocationCoordinate2D(latitude: Double(ring[index + 1]) / 1_000,
                                           longitude: Double(ring[index]) / 1_000)
                }
            }
            guard let exterior = rings.first,
                  let west = exterior.map(\.longitude).min(), let east = exterior.map(\.longitude).max(),
                  let south = exterior.map(\.latitude).min(), let north = exterior.map(\.latitude).max() else { return nil }
            longitude = west...east
            latitude = south...north
        }

        func contains(_ point: CLLocationCoordinate2D, clearance: Double) -> Bool {
            guard latitude.contains(point.latitude), longitude.contains(point.longitude) else { return false }
            let metresPerDegree = 111_195.0
            let longitudeScale = metresPerDegree * cos(point.latitude * .pi / 180)
            var inside = false
            for ring in rings {
                guard var previous = ring.last else { continue }
                for next in ring {
                    let ax = (previous.longitude - point.longitude) * longitudeScale
                    let ay = (previous.latitude - point.latitude) * metresPerDegree
                    let bx = (next.longitude - point.longitude) * longitudeScale
                    let by = (next.latitude - point.latitude) * metresPerDegree
                    if (ay > 0) != (by > 0), ax + (bx - ax) * (-ay) / (by - ay) > 0 { inside.toggle() }
                    // Natural Earth splits land at the date line. The closing edge there is artificial.
                    let dateLine = abs(previous.longitude) == 180 && previous.longitude == next.longitude
                    if !dateLine, Self.segmentDistance(ax: ax, ay: ay, bx: bx, by: by) <= clearance { return false }
                    previous = next
                }
            }
            return inside
        }

        private static func segmentDistance(ax: Double, ay: Double, bx: Double, by: Double) -> Double {
            let dx = bx - ax
            let dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { return hypot(ax, ay) }
            let fraction = min(1, max(0, -(ax * dx + ay * dy) / lengthSquared))
            return hypot(ax + fraction * dx, ay + fraction * dy)
        }
    }

    struct City: Decodable {
        let code: String
        let names: OfflineMapNames
        let longitude: Int
        let latitude: Int
        let rank: Int
        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: Double(latitude) / 1_000, longitude: Double(longitude) / 1_000)
        }
    }

    let countries: [Country]
    let cities: [City]

    static let bundled: Self = {
        guard let url = Bundle.main.url(forResource: "atlas", withExtension: "json", subdirectory: "OfflineMap"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let atlas = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self(countries: [], cities: [])
        }
        return atlas
    }()
}

/// Labels describe the observed area. The coordinate is used only to query the bundled atlas.
enum OfflinePlaceNamer {
    static func label(for coordinate: CLLocationCoordinate2D, uncertainty: CLLocationAccuracy,
                      locale: Locale = OfflineMapLanguage.preferred.locale) -> AreaLabel? {
        guard CLLocationCoordinate2DIsValid(coordinate), uncertainty.isFinite, uncertainty >= 0,
              let country = OfflineMapAtlas.bundled.countries.first(where: { country in
                  // Allow for the atlas's generalised coastline and country boundaries.
                  country.polygons.contains { $0.contains(coordinate, clearance: uncertainty + 1_500) }
              }) else { return nil }

        let countryName = country.names.display(in: locale)
        guard uncertainty <= 5_000 else { return AreaLabel(city: nil, region: nil, country: countryName) }
        let nearby = OfflineMapAtlas.bundled.cities.compactMap { city -> (city: OfflineMapAtlas.City, distance: Double)? in
            guard abs(city.coordinate.latitude - coordinate.latitude) < 0.25 else { return nil }
            let distance = Self.distance(coordinate, city.coordinate)
            return distance <= 30_000 ? (city, distance) : nil
        }.sorted { $0.distance < $1.distance }
        guard let first = nearby.first, first.city.code == country.code, first.distance + uncertainty <= 18_000 else {
            return AreaLabel(city: nil, region: nil, country: countryName)
        }
        let firstName = first.city.names.english
        let competitor = nearby.first { $0.city.code != country.code || $0.city.names.english != firstName }
        // With this margin the nearest city stays the same anywhere in the uncertainty circle.
        guard competitor.map({ $0.distance - first.distance > 2 * uncertainty + 250 }) != false else {
            return AreaLabel(city: nil, region: nil, country: countryName)
        }
        return AreaLabel(city: first.city.names.display(in: locale), region: nil, country: countryName)
    }

    static func distance(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> Double {
        let radians = Double.pi / 180
        let latitude = (rhs.latitude - lhs.latitude) * radians / 2
        let longitude = (rhs.longitude - lhs.longitude) * radians / 2
        let haversine = pow(sin(latitude), 2) + cos(lhs.latitude * radians) * cos(rhs.latitude * radians) * pow(sin(longitude), 2)
        return 12_742_000 * asin(sqrt(min(1, haversine)))
    }
}
