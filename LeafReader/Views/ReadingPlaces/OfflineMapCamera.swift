import CoreLocation
import SwiftUI

/// Wrapped Web Mercator coordinates in a one-unit-wide world. These calculations are local.
struct OfflineMapCamera: Equatable {
    var center: CGPoint
    var scale: CGFloat

    static let circumference = 40_030_229.0
    static let maximumScale = 4_000_000.0

    static func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
        let latitude = min(85.05112878, max(-85.05112878, coordinate.latitude)) * .pi / 180
        return CGPoint(x: (coordinate.longitude + 180) / 360,
                       y: 0.5 - asinh(tan(latitude)) / (2 * .pi))
    }

    static func wrap(_ x: CGFloat) -> CGFloat { x - floor(x) }

    static func world(_ size: CGSize) -> Self {
        Self(center: CGPoint(x: 0.5, y: 0.49), scale: max(1, min(size.width, size.height)))
    }

    static func fit(_ pins: [OfflineMapPin], in size: CGSize) -> Self {
        guard !pins.isEmpty else { return world(size) }
        let points = pins.map { project($0.coordinate) }
        let sorted = points.map { wrap($0.x) }.sorted()
        // Cross the date line if it is the shorter way to enclose the pins.
        let cut = sorted.indices.max { first, second in
            gap(after: first, in: sorted) < gap(after: second, in: sorted)
        } ?? 0
        let start = sorted[(cut + 1) % sorted.count]
        var bounds = CGRect.null
        for (pin, point) in zip(pins, points) {
            let x = wrap(point.x)
            let radius = min(0.45, max(0, pin.radius) / metresAcrossWorld(at: pin.coordinate.latitude))
            let extent = CGRect(x: (x < start ? x + 1 : x) - radius, y: point.y - radius,
                                width: 2 * radius, height: 2 * radius)
            bounds = bounds.union(extent)
        }

        // Leave enough space for the label beside an edge pin and for the map controls.
        let width = max(size.width * 0.74, 1)
        let height = max(size.height * 0.62, 1)
        let detailScale = width * metresAcrossWorld(at: pins[0].coordinate.latitude) / 20_000
        let scale = min(maximumScale, width / max(bounds.width, 0.000001),
                        height / max(bounds.height, 0.000001), detailScale)
        return Self(center: CGPoint(x: wrap(bounds.midX), y: min(1, max(0, bounds.midY))),
                    scale: max(world(size).scale, scale))
    }

    private static func gap(after index: Int, in values: [CGFloat]) -> CGFloat {
        let next = index + 1 < values.count ? values[index + 1] : values[0] + 1
        return next - values[index]
    }

    static func metresAcrossWorld(at latitude: Double) -> Double {
        circumference * cos(min(85.05, max(-85.05, latitude)) * .pi / 180)
    }

    func screen(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let delta = point.x - center.x
        return CGPoint(x: (delta - delta.rounded()) * scale + size.width / 2,
                       y: (point.y - center.y) * scale + size.height / 2)
    }

    func radius(_ pin: OfflineMapPin) -> CGFloat {
        pin.radius * scale / Self.metresAcrossWorld(at: pin.coordinate.latitude)
    }

    func moved(_ offset: CGSize) -> Self {
        Self(center: CGPoint(x: Self.wrap(center.x - offset.width / scale),
                             y: min(1, max(0, center.y - offset.height / scale))),
             scale: scale)
    }

    func zoomed(by factor: CGFloat, around anchor: CGPoint, in size: CGSize) -> Self {
        let nextScale = min(Self.maximumScale, max(Self.world(size).scale, scale * factor))
        let dx = anchor.x - size.width / 2
        let dy = anchor.y - size.height / 2
        let adjustment = 1 / scale - 1 / nextScale
        return Self(center: CGPoint(x: Self.wrap(center.x + dx * adjustment),
                                    y: min(1, max(0, center.y + dy * adjustment))),
                    scale: nextScale)
    }

    var metresPerPoint: Double {
        let latitudeCosine = 1 / cosh((0.5 - center.y) * 2 * .pi)
        return Self.circumference * latitudeCosine / scale
    }
}
