import MapKit

/// What a reading map shows: a centre and the span around it. Saved by the screen so that
/// coming Back shows the same area. Fitting is worked out here, on the device.
struct ReadingMapCamera: Equatable {
    var center: CLLocationCoordinate2D
    var latitudeDelta: Double
    var longitudeDelta: Double

    init(center: CLLocationCoordinate2D, latitudeDelta: Double, longitudeDelta: Double) {
        self.center = center
        self.latitudeDelta = min(180, max(0, latitudeDelta))
        self.longitudeDelta = min(360, max(0, longitudeDelta))
    }

    init(_ region: MKCoordinateRegion) {
        self.init(center: region.center, latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta)
    }

    /// A map rect, which may run past the date line.
    init(_ rect: MKMapRect) {
        let world = MKMapSize.world
        let midX = rect.midX.truncatingRemainder(dividingBy: world.width)
        let top = MKMapPoint(x: midX, y: max(0, rect.minY)).coordinate.latitude
        let bottom = MKMapPoint(x: midX, y: min(world.height, rect.maxY)).coordinate.latitude
        let center = MKMapPoint(x: midX < 0 ? midX + world.width : midX, y: rect.midY).coordinate
        self.init(center: center, latitudeDelta: abs(top - bottom), longitudeDelta: rect.width / world.width * 360)
    }

    var region: MKCoordinateRegion {
        MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latitudeDelta, longitudeDelta: longitudeDelta))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.center.latitude == rhs.center.latitude && lhs.center.longitude == rhs.center.longitude
            && lhs.latitudeDelta == rhs.latitudeDelta && lhs.longitudeDelta == rhs.longitudeDelta
    }

    /// The narrowest area a fit shows, so a single small place keeps its town around it.
    static let detailWidth: CLLocationDistance = 27_000
    static let widestLongitude = 180.0

    static var world: Self {
        Self(center: CLLocationCoordinate2D(latitude: 20, longitude: 0), latitudeDelta: 140, longitudeDelta: widestLongitude)
    }

    /// Ground distance across one screen point at the centre of the map.
    func metresPerPoint(width: CGFloat) -> Double {
        guard width > 0 else { return .infinity }
        let metresPerDegree = 111_319.49 * cos(min(85, abs(center.latitude)) * .pi / 180)
        return longitudeDelta * metresPerDegree / Double(width)
    }

    /// Half or twice the span around the same centre.
    func zoomed(by factor: Double) -> Self {
        guard factor > 0 else { return self }
        return Self(center: center, latitudeDelta: latitudeDelta / factor, longitudeDelta: longitudeDelta / factor)
    }

    /// The widest view, turned to face the places rather than the prime meridian.
    static func world(around pins: [ReadingMapPin]) -> Self {
        guard !pins.isEmpty else { return world }
        var turned = world
        turned.center.longitude = fit(pins).center.longitude
        return turned
    }

    var isWorld: Bool { longitudeDelta >= Self.widestLongitude - 1 }

    /// Every place and its recorded uncertainty, with room for labels and the controls.
    /// Crosses the date line when that is the shorter way round.
    static func fit(_ pins: [ReadingMapPin]) -> Self {
        guard !pins.isEmpty else { return world }
        let worldWidth = MKMapSize.world.width
        let points = pins.map { MKMapPoint($0.coordinate) }
        let xs = points.map(\.x).sorted()
        // The widest empty stretch of longitude is where the fitted area should not be.
        var cut = 0
        var widest = -Double.infinity
        for index in xs.indices {
            let next = index + 1 < xs.count ? xs[index + 1] : xs[0] + worldWidth
            if next - xs[index] > widest { widest = next - xs[index]; cut = index }
        }
        let start = xs[(cut + 1) % xs.count]
        var rect = MKMapRect.null
        for (pin, point) in zip(pins, points) {
            let metres = max(0, pin.radius) * MKMapPointsPerMeterAtLatitude(pin.coordinate.latitude)
            let x = point.x < start ? point.x + worldWidth : point.x
            rect = rect.union(MKMapRect(x: x - metres, y: point.y - metres, width: 2 * metres, height: 2 * metres))
        }
        let detail = detailWidth * MKMapPointsPerMeterAtLatitude(pins[0].coordinate.latitude)
        let width = max(rect.width / 0.74, detail)
        let height = max(rect.height / 0.62, detail * 0.6)
        let padded = MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        let fitted = Self(padded)
        return fitted.longitudeDelta > widestLongitude ? world : fitted
    }
}
