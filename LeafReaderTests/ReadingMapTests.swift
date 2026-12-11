import CoreLocation
import UIKit
import XCTest
@testable import LeafReader

final class ReadingMapTests: XCTestCase {
    private let kyoto = CLLocationCoordinate2D(latitude: 35.032, longitude: 135.748)

    private let english = Locale(identifier: "en")

    private func label(_ latitude: Double, _ longitude: Double, _ uncertainty: Double, _ locale: Locale? = nil) -> AreaLabel? {
        OfflinePlaceNamer.label(for: CLLocationCoordinate2D(latitude: latitude, longitude: longitude), uncertainty: uncertainty,
                                locale: locale ?? english)
    }

    func testBundledPlaceNamesNameKyotoInEnglishAndChinese() {
        XCTAssertGreaterThan(PlaceNameData.bundled.tileCount, 500)
        XCTAssertEqual(OfflinePlaceNamer.label(for: kyoto, uncertainty: 100, locale: english)?.city, "Kyoto")
        let chinese = OfflinePlaceNamer.label(for: kyoto, uncertainty: 100, locale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(chinese?.city, "京都市")
        XCTAssertEqual(chinese?.country, "日本")
        XCTAssertEqual(OfflinePlaceNamer.label(for: kyoto, uncertainty: 100, locale: Locale(identifier: "zh-Hant"))?.country, "日本")
    }

    /// 1.61 named these by their country: the atlas knew no town nearer than Seattle, and
    /// they are more than 18 km from it.
    func testSeattleSuburbsMoreThan18KmOutAreNamedByTheirTownNotTheCountry() {
        let suburbs: [(String, Double, Double)] = [("Redmond", 47.674, -122.121), ("Bothell", 47.760, -122.205),
                                                    ("Kent", 47.380, -122.235), ("Issaquah", 47.530, -122.032),
                                                    ("Sammamish", 47.616, -122.036), ("Woodinville", 47.754, -122.163)]
        let seattle = CLLocationCoordinate2D(latitude: 47.606, longitude: -122.332)
        for (town, latitude, longitude) in suburbs {
            let fromSeattle = OfflinePlaceNamer.distance(seattle, CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
            for precision in [ReadingArea.Precision.spot, .neighbourhood] {
                // The atlas needed the whole area within 18 km of its city.
                if precision == .neighbourhood { XCTAssertGreaterThan(fromSeattle + PlaceAreaGrid.radius(precision), 18_000, town) }
                let named = label(latitude, longitude, PlaceAreaGrid.radius(precision))
                XCTAssertEqual(named?.city, town, "\(town) at \(precision)")
                XCTAssertEqual(named?.country, "United States", town)
                XCTAssertNotEqual(named?.name, "United States", town)
            }
        }
        XCTAssertEqual(label(47.674, -122.121, 750, Locale(identifier: "zh-Hans"))?.city, "雷德蒙德")
        XCTAssertEqual(label(47.674, -122.121, 750, Locale(identifier: "zh-Hans"))?.country, "美国")
        XCTAssertEqual(label(47.610, -122.201, 750, Locale(identifier: "zh-Hant"))?.city, "貝爾維尤")
    }

    func testANeighbourhoodIsNamedWithItsTownWhenTheAreaIsSmallEnough() {
        let greenwood = label(47.690, -122.355, 750)
        XCTAssertEqual(greenwood?.neighbourhood, "Greenwood")
        XCTAssertEqual(greenwood?.city, "Seattle")
        XCTAssertEqual(greenwood?.name, "Greenwood, Seattle")
        // A city-sized area is too wide to say which part of town it was.
        XCTAssertNil(label(47.690, -122.355, 5_000)?.neighbourhood)
        XCTAssertEqual(label(47.690, -122.355, 5_000)?.city, "Seattle")
        XCTAssertEqual(AreaLabel(neighbourhood: "国会山", city: "西雅图").name, "西雅图国会山")
        XCTAssertEqual(label(47.623, -122.319, 750)?.name, "Capitol Hill, Seattle")
        XCTAssertEqual(label(47.651, -122.350, 150)?.name, "Fremont, Seattle")
        // "Downtown Seattle, Seattle" says the town twice.
        XCTAssertEqual(label(47.606, -122.332, 750)?.name, "Seattle")
    }

    func testWideAreasFromApproximateLocationAreNamedAfterAKnownTown() {
        // City-sized (about 5 km): the town itself when it has 10,000 people.
        XCTAssertEqual(label(47.610, -122.201, 5_000)?.city, "Bellevue")
        XCTAssertEqual(label(47.674, -122.121, 5_000)?.city, "Redmond")
        XCTAssertEqual(label(47.606, -122.332, 5_000)?.city, "Seattle")
        // Region-sized (50 km): a town of 100,000 or more.
        XCTAssertEqual(label(47.606, -122.332, 50_000)?.city, "Seattle")
        XCTAssertEqual(label(35.032, 135.748, 50_000)?.city, "Kyoto")
    }

    func testNoPlaceIsNamedByItsCountryAndNothingIsInventedAtSea() {
        XCTAssertNil(AreaLabel(country: "United States").name)
        XCTAssertEqual(AreaLabel(region: "Washington", country: "United States").name, "Washington")
        let ocean = CLLocationCoordinate2D(latitude: 10, longitude: -135)
        XCTAssertNil(OfflinePlaceNamer.label(for: ocean, uncertainty: 50))
        XCTAssertNil(OfflinePlaceNamer.label(for: kyoto, uncertainty: -.infinity))
        XCTAssertNil(OfflinePlaceNamer.label(for: kyoto, uncertainty: -1))
        XCTAssertNil(OfflinePlaceNamer.label(for: CLLocationCoordinate2D(latitude: 91, longitude: 0), uncertainty: 50))
    }

    func testFitCrossesTheDateLineTheShortWayAndZoomsAroundTheCentre() {
        let pins = [169.0, -169.0].map { longitude in
            ReadingMapPin(id: String(longitude), coordinate: CLLocationCoordinate2D(latitude: 40, longitude: longitude),
                          radius: 2_000, title: "Fixture")
        }
        let camera = ReadingMapCamera.fit(pins)
        // Centred on the date line, about 22° wide rather than the 338° the long way round.
        XCTAssertEqual(abs(camera.center.longitude), 180, accuracy: 0.5)
        XCTAssertLessThan(camera.longitudeDelta, 40)
        XCTAssertGreaterThan(camera.longitudeDelta, 22)
        XCTAssertFalse(camera.isWorld)

        let zoomed = camera.zoomed(by: 2)
        XCTAssertEqual(zoomed.center.longitude, camera.center.longitude)
        XCTAssertEqual(zoomed.metresPerPoint(width: 366), camera.metresPerPoint(width: 366) / 2, accuracy: 0.01)
        XCTAssertTrue(ReadingMapCamera.world.isWorld)
        XCTAssertEqual(ReadingMapCamera.fit([]), .world)
    }

    @MainActor
    func testMapHitViewRejectsTheExteriorDragAndRoundedCorners() {
        let page = UIScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 820))
        let map = ReadingMapHitView(frame: CGRect(x: 16, y: 326, width: 370, height: 410))
        // A descendant with generous hit bounds still cannot take a hit outside the map.
        let content = UIView(frame: map.bounds.insetBy(dx: -20, dy: -20))
        map.addSubview(content)
        page.addSubview(map)

        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 318), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 738), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 17, y: 327), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 327), with: nil), content)
    }

    func testFitShowsTheRecordedUncertaintyWithTheTownAround() {
        let small = ReadingMapPin(id: "small", coordinate: kyoto, radius: 150, title: "Fixture")
        let camera = ReadingMapCamera.fit([small])
        XCTAssertEqual(camera.center.latitude, kyoto.latitude, accuracy: 0.01)
        XCTAssertEqual(camera.center.longitude, kyoto.longitude, accuracy: 0.01)
        // Even a nearby spot shows about 27 km across, so the map has a town to read.
        XCTAssertEqual(camera.metresPerPoint(width: 366) * 366, ReadingMapCamera.detailWidth, accuracy: 1_500)

        let wide = ReadingMapPin(id: "wide", coordinate: kyoto, radius: 20_000, title: "Fixture")
        let across = ReadingMapCamera.fit([wide]).metresPerPoint(width: 366) * 366
        XCTAssertGreaterThan(across, 40_000)
        XCTAssertLessThan(across, 80_000)
    }

    func testThePrivacySentenceSaysWhatAppleSeesInEachLanguage() {
        let english = ReadingMapPrivacy.text(OfflineMapLanguage(locale: Locale(identifier: "en")))
        XCTAssertTrue(english.contains("Apple sees the area a map shows"))
        XCTAssertTrue(english.contains("never sends Apple your reading places"))
        XCTAssertTrue(ReadingMapPrivacy.text(OfflineMapLanguage(locale: Locale(identifier: "zh-Hans"))).contains("Apple 地图"))
        XCTAssertTrue(ReadingMapPrivacy.text(OfflineMapLanguage(locale: Locale(identifier: "zh-Hant"))).contains("傳送"))
    }
}
