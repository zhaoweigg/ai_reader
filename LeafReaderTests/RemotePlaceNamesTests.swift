import CoreLocation
import XCTest
@testable import LeafReader

/// Places far from any town: named after the settlement or park they are in, else "Near" the
/// closest town. None of those is a city.
@MainActor
final class RemotePlaceNamesTests: XCTestCase {
    private let english = Locale(identifier: "en"), simplified = Locale(identifier: "zh-Hans"), traditional = Locale(identifier: "zh-Hant")
    /// Well-known spots: 75 km east of Alice Springs, the Racetrack in Death Valley, Birdsville, mid-Pacific.
    private let outback = (-23.55, 134.6), racetrack = (36.6813, -117.5627), birdsville = (-25.8989, 139.352), pacific = (10.0, -135.0)

    private func label(_ place: (Double, Double), _ uncertainty: Double = 750, _ locale: Locale? = nil) -> AreaLabel? {
        OfflinePlaceNamer.label(for: CLLocationCoordinate2D(latitude: place.0, longitude: place.1), uncertainty: uncertainty, locale: locale ?? english)
    }
    private func area(_ id: String, _ place: (Double, Double), name: String? = nil, label: AreaLabel? = nil,
                      precision: ReadingArea.Precision = .neighbourhood) -> ReadingArea {
        ReadingArea(id: id, latitude: place.0, longitude: place.1, radius: PlaceAreaGrid.radius(precision), precision: precision, label: label, personalName: name)
    }
    private func visit(_ area: String, day: Int = 1, from: Double = 0.1, to: Double = 0.12) -> PlaceVisit {
        PlaceVisit(edition: "book", day: LocalDay(year: 2026, month: 11, day: day), mode: .read,
                   range: VisitRange(start: "a", end: "b", startFraction: from, endFraction: to, chapterID: "c0", endChapterID: "c0", chapter: "Chapter 1"), areaID: area)
    }
    private let edition = PlaceEdition(fingerprint: "book", title: "Night Ferry", author: "Aiko Maren", format: .epub)

    // MARK: The names

    func testFarFromAnyTownAPlaceIsNearTheClosestInEachLanguage() throws {
        let place = try XCTUnwrap(label(outback))
        XCTAssertEqual(place.name, "Near Alice Springs")
        XCTAssertEqual(place.line(in: english), "Near Alice Springs · Northern Territory, Australia")
        XCTAssertNil(place.city)
        XCTAssertEqual(label(outback, 750, simplified)?.line(in: simplified), "艾丽斯斯普林斯附近 · 澳大利亚北领地")
        XCTAssertEqual(label(outback, 750, traditional)?.line(in: traditional), "愛麗斯泉附近 · 澳洲北領地")
        // In mid-ocean, more than 300 km from every town, there is still nothing to say.
        for uncertainty in [150.0, 750, 5_000, 50_000] { XCTAssertNil(label(pacific, uncertainty)) }
        XCTAssertNil(label((30, -40)))
    }

    func testASettlementOrAParkNamesThePlacesInItAndNotTheOnesOutside() {
        XCTAssertEqual(label(birdsville)?.line(in: english), "Birdsville · Queensland, Australia")
        XCTAssertEqual(label(birdsville)?.spot, "Birdsville")
        XCTAssertEqual(label(racetrack)?.line(in: english), "Death Valley National Park · California, United States")
        XCTAssertEqual(label(racetrack, 750, simplified)?.name, "死亡谷国家公园")
        // Both, when there is a settlement at hand in a park.
        XCTAssertEqual(label((36.4572, -116.8656))?.name, "Furnace Creek, Death Valley National Park")
        XCTAssertEqual(label((36.4572, -116.8656), 750, simplified)?.name, "死亡谷国家公园弗尼斯克里克")
        // Yellowstone reaches 40 km from its middle; 25 km past its east edge is not in it.
        for inside in [(44.4605, -110.8281), (44.8986, -110.22)] { XCTAssertEqual(label(inside)?.name, "Yellowstone National Park") }
        XCTAssertEqual(label((44.47, -109.65))?.name, "Near Cody")
        for place in [birdsville, racetrack, (44.4605, -110.8281), (44.47, -109.65)] { XCTAssertNil(label(place)?.city) }
    }

    /// Nothing new replaces the name of a town, a ward or a city park.
    func testTownsTheirEdgesAndTheirParksKeepTheirNames() {
        let names: [(String, (Double, Double))] = [
            ("Alice Springs", (-23.698, 133.881)), ("Alice Springs", (-23.807, 133.902)), ("Arashiyama, Kyoto", (35.0094, 135.6668)),
            ("Seattle", (47.606, -122.332)), ("Bothell", (47.76, -122.205)), ("Montmartre, Paris", (48.8867, 2.3431)),
            ("Golden Gate Park, San Francisco", (37.7694, -122.4862)), ("Nairobi", (-1.3733, 36.8589)), ("Cape Town", (-33.9628, 18.4098)),
            ("Moab", (38.62, -109.62)), ("Reykjavík", (64.1466, -21.9426))]
        for (name, place) in names {
            XCTAssertEqual(label(place)?.name, name)
            XCTAssertNotNil(label(place)?.city, name)
            XCTAssertNil(label(place)?.near, name)
            XCTAssertNil(label(place)?.spot, name)
        }
    }

    /// The region and country are where the visit was, whichever side the town is on.
    func testAcrossABorderTheRegionAndCountryAreTheVisitsOwn() {
        let alberta = label((49.07, -111.3))
        XCTAssertEqual(alberta?.countryCode, "CA")
        XCTAssertEqual(alberta?.region, "Alberta")
        XCTAssertEqual(alberta?.near?.hasPrefix("Near "), true)
        // A park in two states: this corner of Yellowstone is in Montana, its middle in Wyoming.
        XCTAssertEqual(label((44.95, -111.05))?.region, "Montana")
        XCTAssertEqual(label((44.6, -110.5))?.region, "Wyoming")
        XCTAssertEqual(PlaceNameData.bundled.region(at: CLLocationCoordinate2D(latitude: 46.9, longitude: 103.8))?.country, "MN")
        XCTAssertNil(PlaceNameData.bundled.region(at: CLLocationCoordinate2D(latitude: 10, longitude: -135)))
        // The corners of the map are looked up safely.
        for corner in [(90.0, 180.0), (-90, -180), (89.99, 179.99), (0, 180), (0, -180)] { _ = label(corner) }
    }

    // MARK: Not a city

    /// Two camps 60 km apart in one park, or near one town, are two places: no shared pin, no
    /// city key, and visits there on one day stay two visits.
    func testPlacesInOneParkOrNearOneTownAreNotOneCity() throws {
        let camps = [("park", (36.2461, -117.1), (36.75, -117.5)), ("near", outback, (-23.2, 134.45))]
        for (kind, first, second) in camps {
            let one = area("one", first, label: label(first)), two = area("two", second, label: label(second))
            XCTAssertEqual(one.title, two.title, "\(kind): the same name for both")
            XCTAssertNotNil(one.title)
            XCTAssertNil(one.cityKey)
            let journal = ReadingPlaceJournal()
            XCTAssertTrue(journal.save(edition))
            for area in [one, two] { XCTAssertTrue(journal.save(area)) }
            XCTAssertNotNil(journal.record(visit("one")))
            XCTAssertNotNil(journal.record(visit("two", from: 0.12, to: 0.14)))
            XCTAssertFalse(journal.contents.samePlace("one", "two"))
            var merged = journal.contents
            XCTAssertFalse(merged.mergeResumedVisits(), kind)
            XCTAssertEqual(merged.visits.count, 2, kind)
            // Diagnostics says why two visits under one name stay two rows.
            let apart = merged.keptApart()
            XCTAssertEqual(apart.map(\.place), [one.title], kind)
            XCTAssertEqual(apart.map(\.pairs.count), [1], kind)
            guard case .apart(let metres)? = apart.first?.pairs.first?.reason else { return XCTFail("\(kind): \(apart)") }
            XCTAssertGreaterThan(metres, 30_000, kind)
            let index = ReadingPlacesIndex(journal: journal, year: nil, query: "", locale: english)
            XCTAssertEqual(index.groups.count, 2, kind)
            XCTAssertTrue(index.groups.allSatisfy { $0.children.isEmpty && $0.id.hasPrefix("area:") }, kind)
            let book = try XCTUnwrap(BookPlaces.load(edition: "book", journal: journal, library: LibraryStore(root: try temporaryFolder(), seedSamples: false)))
            XCTAssertEqual(book.places.count, 2, kind)
            XCTAssertEqual(BookJourney.cityCandidates(areas: [one, two]), [], "\(kind): never offered on a share card")
        }
        // Two areas that touch are one place, as unnamed ones always were.
        let near = (outback.0 + 0.005, outback.1)
        XCTAssertNil(ReadingPlaceJournal.Contents.separation(area("a", outback, label: label(outback)), area("b", near, label: label(near))))
        // A real town beside them is still offered.
        let kyoto = (35.032, 135.748)
        XCTAssertEqual(BookJourney.cityCandidates(areas: [area("k", kyoto, label: label(kyoto)), area("o", outback, label: label(outback)),
                                                          area("b", birdsville, label: label(birdsville)), area("p", racetrack, label: label(racetrack))]).map(\.name), ["Kyoto"])
    }

    // MARK: Places recorded before

    private func contentsFrom185() -> ReadingPlaceJournal.Contents {
        var contents = ReadingPlaceJournal.Contents()
        contents.placeNames = 2
        contents.editions["book"] = edition
        var hidden = area("hidden", racetrack)
        hidden.isHidden = true
        for area in [area("outback", outback), area("birdsville", birdsville), area("named", outback, name: "Desert camp"), area("sea", pacific), hidden] {
            contents.areas[area.id] = area
            contents.visits.append(visit(area.id, day: contents.visits.count + 1))
            contents.visits[contents.visits.count - 1].order = contents.visits.count
        }
        contents.nextOrder = contents.visits.count + 1
        return contents
    }

    private func check(_ journal: ReadingPlaceJournal) {
        let areas = journal.contents.areas
        XCTAssertEqual(journal.contents.placeNames, 3)
        XCTAssertEqual(areas["outback"]?.label?.near?.isEmpty, false)
        XCTAssertEqual(areas["outback"]?.label?.countryCode, "AU")
        XCTAssertEqual(areas["birdsville"]?.label?.spot?.isEmpty, false)
        XCTAssertEqual(areas["named"]?.title, "Desert camp")
        XCTAssertNil(areas["sea"]?.title)
        XCTAssertEqual(areas["hidden"]?.isHidden, true)
        XCTAssertEqual(journal.contents.visits.count, 5)
        XCTAssertFalse(ReadingPlacesIndex(journal: journal, year: nil, query: "", locale: english).areas.contains { $0.title.contains("Death Valley") })
    }

    func testUnnamedAreasFrom185GetNamesWhenTheJournalOpens() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafRemoteNames"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(contentsFrom185()).write(to: directory.appendingPathComponent("journal.json"))
        let journal = ReadingPlaceJournal(directory: directory)
        check(journal)
        XCTAssertEqual(ReadingPlaceJournal(directory: directory).contents, journal.contents, "Written back once")
    }

    func testARecoveryCopyFrom185RestoresAndGetsNames() throws {
        let original = ReadingPlaceJournal()
        XCTAssertTrue(original.save(edition))
        var copy = try original.recoveryCopy(device: UUID(), now: Date())
        let recovery = copy.snapshot.recovery
        copy.snapshot = contentsFrom185()
        copy.snapshot.recovery = recovery
        let restored = ReadingPlaceJournal()
        try restored.restore(copy, localDevice: UUID())
        check(restored)
    }

    func testSearchFindsRemotePlacesByNameRegionAndCountryInEachLanguage() throws {
        let journal = ReadingPlaceJournal()
        XCTAssertTrue(journal.save(edition))
        for (id, place) in [("outback", outback), ("birdsville", birdsville), ("valley", racetrack), ("sea", pacific)] {
            XCTAssertTrue(journal.save(area(id, place, label: label(place))))
            XCTAssertNotNil(journal.record(visit(id)))
        }
        func found(_ query: String, _ locale: Locale? = nil) -> [String] {
            ReadingPlacesIndex(journal: journal, year: nil, query: query, locale: locale ?? english).groups.map(\.title)
        }
        XCTAssertEqual(found(""), ["Birdsville", "Death Valley National Park", "Near Alice Springs", "Unnamed place"])
        XCTAssertTrue(found("", simplified).contains("死亡谷国家公园"), "\(found("", simplified))")
        XCTAssertEqual(found("alice"), ["Near Alice Springs"])
        XCTAssertEqual(found("near"), ["Near Alice Springs"])
        XCTAssertEqual(found("附近"), ["Near Alice Springs"])
        XCTAssertEqual(found("愛麗斯泉"), ["Near Alice Springs"])
        XCTAssertEqual(found("Alice Springs", simplified), ["艾丽斯斯普林斯附近"])
        XCTAssertEqual(found("death valley"), ["Death Valley National Park"])
        XCTAssertEqual(found("Australia"), ["Birdsville", "Near Alice Springs"])
        XCTAssertEqual(found("加利福尼亚"), ["Death Valley National Park"])
        XCTAssertEqual(journal.search("Alice").map(\.id), ["outback"])
        XCTAssertEqual(journal.search("Birdsville").map(\.id), ["birdsville"])
        XCTAssertEqual(Set(journal.search("Queensland").map(\.id)), ["birdsville"])
    }

    // MARK: The exact position

    private func fix(_ place: (Double, Double), accuracy: Double = 10) -> PlaceFix {
        PlaceFix(latitude: place.0, longitude: place.1, accuracy: accuracy, timestamp: Date(timeIntervalSinceReferenceDate: 800_100_200))
    }

    /// A visit is named from its exact position and accuracy; what it is not in stays out of its name.
    func testAnExactPositionIsNamedAfterItsSettlementItsParkOrTheClosestTown() throws {
        let places = [("near", outback, "Near Alice Springs"), ("park", racetrack, "Death Valley National Park"), ("settlement", birdsville, "Birdsville"),
                      ("both", (36.4572, -116.8656), "Furnace Creek, Death Valley National Park")]
        for (id, place, name) in places {
            XCTAssertEqual(label(place, 10)?.name, name)
            let journal = ReadingPlaceJournal()
            XCTAssertTrue(journal.save(edition))
            // The area's middle is half a kilometre from where the reader was.
            let cell = area(id, (place.0 + 0.004, place.1))
            var here = visit(id)
            here.position = fix(place)
            var asked: [(CLLocationCoordinate2D, Double)] = []
            XCTAssertNotNil(journal.record(here, in: cell, namer: { point, uncertainty in
                asked.append((point, uncertainty))
                return OfflinePlaceNamer.label(for: point, uncertainty: uncertainty, locale: Locale(identifier: "en"))
            }))
            XCTAssertTrue(asked.contains { $0.0.latitude == place.0 && $0.0.longitude == place.1 && $0.1 == 10 }, id)
            let named = try XCTUnwrap(journal.area(id))
            XCTAssertEqual(named.title, name)
            XCTAssertNil(named.cityKey, "\(id): never a city")
            XCTAssertEqual(named.latitude, cell.latitude, "\(id): the area stays where it was")
            XCTAssertEqual(ReadingPlacesIndex(journal: journal, year: nil, query: "", locale: english).groups.map(\.title), [name])
            XCTAssertEqual(BookJourney.cityCandidates(areas: [named]), [], id)
        }
    }

    /// An area with no name gets one when a later visit there brings an exact position; the old
    /// visit shares it. A named, a hidden and a mid-ocean place stay as they were.
    func testAnOldUnnamedVisitGetsItsNameWhenAnExactPositionArrivesLater() throws {
        let journal = ReadingPlaceJournal()
        XCTAssertTrue(journal.save(edition))
        var hidden = area("hidden", racetrack)
        hidden.isHidden = true
        for (day, area) in [area("outback", outback), area("named", birdsville, name: "Desert camp"), area("sea", pacific), hidden].enumerated() {
            XCTAssertTrue(journal.save(area))
            XCTAssertNotNil(journal.record(visit(area.id, day: day + 1)))
        }
        XCTAssertNil(journal.area("outback")?.title)
        let namer: (CLLocationCoordinate2D, Double) -> AreaLabel? = { OfflinePlaceNamer.label(for: $0, uncertainty: $1, locale: Locale(identifier: "en")) }
        for (id, place) in [("outback", outback), ("named", birdsville), ("sea", pacific), ("hidden", racetrack)] {
            var later = visit(id, day: 20, from: 0.3, to: 0.32)
            later.position = fix((place.0 + 0.002, place.1))
            XCTAssertNotNil(journal.record(later, namer: namer))
        }
        XCTAssertEqual(journal.area("outback")?.title, "Near Alice Springs")
        XCTAssertEqual(journal.areas().first { $0.id == "outback" }?.visitCount, 2, "Both visits are at the place now named")
        XCTAssertEqual(journal.area("named")?.title, "Desert camp")
        XCTAssertNil(journal.area("sea")?.title)
        XCTAssertEqual(journal.contents.areas["hidden"]?.isHidden, true)
        XCTAssertNil(journal.contents.areas["hidden"]?.label)
    }

    /// At a town's edge, an exact position just outside the town does not take a small area out of
    /// it: "Alice Springs" never turns into "Near Alice Springs", nor Moab into the park beside it.
    func testABetterPositionNeverTakesASmallAreaOutOfItsTown() throws {
        let namer: (CLLocationCoordinate2D, Double) -> AreaLabel? = { OfflinePlaceNamer.label(for: $0, uncertainty: $1, locale: Locale(identifier: "en")) }
        // North of Alice Springs and of Moab, on either side of where the town stops.
        let cases: [(String, ReadingArea.Precision, (Double, Double), PlaceFix, String?, String)] = [
            ("near", .neighbourhood, (-23.574, 133.881), fix((-23.5705, 133.881)), "Near Alice Springs", "Alice Springs"),
            ("park", .neighbourhood, (38.661, -109.5498), fix((38.663, -109.5498)), "Arches National Park", "Moab"),
            ("spot", .spot, (-23.5775, 133.881), fix((-23.5768, 133.881), accuracy: 5), "Near Alice Springs", "Alice Springs"),
            // The other way round the position wins: the area is outside, the reader was in the town.
            ("inside", .spot, (-23.5764, 133.881), fix((-23.5776, 133.881), accuracy: 100), "Alice Springs", "Alice Springs"),
            // Five kilometres wide, its town can be far away: the position's own name wins.
            ("wide", .city, (-23.54, 133.881), fix((-23.56, 133.881), accuracy: 1_500), "Near Alice Springs", "Near Alice Springs")
        ]
        for (id, precision, centre, position, alone, expected) in cases {
            let cell = area(id, centre, precision: precision)
            XCTAssertEqual(namer(position.coordinate, position.accuracy)?.name, alone, "\(id): the position by itself")
            XCTAssertEqual(label(centre, cell.radius)?.name, id == "inside" ? "Near Alice Springs" : id == "park" ? "Moab" : "Alice Springs", "\(id): the area by itself")
            let journal = ReadingPlaceJournal()
            XCTAssertTrue(journal.save(edition))
            var here = visit(id)
            here.position = position
            XCTAssertNotNil(journal.record(here, in: cell, namer: namer))
            XCTAssertEqual(journal.area(id)?.title, expected, id)
            XCTAssertEqual(ReadingPlacesIndex(journal: journal, year: nil, query: "", locale: english).groups.map(\.title), [expected], "\(id): Library")
            // Named again when the data changes, it is the same.
            var again = journal.contents
            again.areas[id]?.label = nil
            again.renamePlaces(namer: namer)
            XCTAssertEqual(again.areas[id]?.label, journal.contents.areas[id]?.label, "\(id): named again")
        }
    }

    /// Whichever of two positions arrives first, inside the town or outside it, the name is the same.
    func testTheOrderOfPositionsDoesNotChangeTheName() throws {
        let namer: (CLLocationCoordinate2D, Double) -> AreaLabel? = { OfflinePlaceNamer.label(for: $0, uncertainty: $1, locale: Locale(identifier: "en")) }
        for precise in [5.0, 40] {
            let outside = fix((-23.5705, 133.881)), inside = fix((-23.579, 133.881), accuracy: precise)
            for order in [[outside, inside], [inside, outside]] {
                let journal = ReadingPlaceJournal()
                XCTAssertTrue(journal.save(edition))
                for (day, position) in order.enumerated() {
                    var here = visit("edge", day: day + 1)
                    here.position = position
                    XCTAssertNotNil(journal.record(here, in: area("edge", (-23.574, 133.881)), namer: namer))
                    XCTAssertEqual(journal.area("edge")?.title, "Alice Springs")
                }
                XCTAssertEqual(journal.contents.namingPositions()["edge"], precise == 5 ? inside : outside)
            }
        }
    }

    /// A label written by this version still opens in an older one, and an old one here.
    func testLabelsReadBothWays() throws {
        let old = #"{"region":"Washington","country":"United States","countryCode":"US","city":"Bothell"}"#
        XCTAssertEqual(try JSONDecoder().decode(AreaLabel.self, from: Data(old.utf8)).name, "Bothell")
        let near = try XCTUnwrap(label(outback))
        XCTAssertEqual(try JSONDecoder().decode(AreaLabel.self, from: JSONEncoder().encode(near)), near)
    }

    func testARemoteLookupIsQuick() {
        // A fresh copy of the data, so every tile is opened for the first time.
        let data = PlaceNameData(url: Bundle.main.url(forResource: "places", withExtension: "bin", subdirectory: "Places"))
        let start = Date()
        for place in [outback, racetrack, (67.0, -45.5), (38.9, 83.0), (20.0, 50.5)] {
            _ = OfflinePlaceNamer.label(for: CLLocationCoordinate2D(latitude: place.0, longitude: place.1), uncertainty: 750, locale: english, data: data)
        }
        print("Five first lookups far from towns: \(Date().timeIntervalSince(start)) s")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
