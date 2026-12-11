import SwiftUI

enum OfflineMapBackdrop {
    private struct AtlasPaths {
        let land: Path
        let countryEdges: Path

        init() {
            var land = Path()
            var edges = Path()
            for country in OfflineMapAtlas.bundled.countries {
                for polygon in country.polygons {
                    for ring in polygon.rings {
                        guard var previous = ring.last else { continue }
                        let start = OfflineMapCamera.project(previous)
                        land.move(to: start)
                        edges.move(to: start)
                        for next in ring {
                            let point = OfflineMapCamera.project(next)
                            land.addLine(to: point)
                            if (abs(previous.longitude) == 180 && previous.longitude == next.longitude)
                                || (abs(previous.latitude) >= 85.05 && abs(next.latitude) >= 85.05) {
                                edges.move(to: point)
                            } else {
                                edges.addLine(to: point)
                            }
                            previous = next
                        }
                        land.closeSubpath()
                    }
                }
            }
            self.land = land
            countryEdges = edges
        }
    }

    private static let paths = AtlasPaths()

    static func draw(context: GraphicsContext, size: CGSize, camera: OfflineMapCamera, theme: ReadingTheme,
                     locale: Locale, avoiding: [CGRect]) {
        let land = theme.isDark ? Color(hex: "#283C43") : theme.surface
        let boundary = theme.isDark ? Color(hex: "#536B73") : Color(hex: "#A3B8B5")
        let origin = CGPoint(x: size.width / 2 - camera.center.x * camera.scale,
                             y: size.height / 2 - camera.center.y * camera.scale)
        for wrap in -2...2 {
            let x = origin.x + CGFloat(wrap) * camera.scale
            guard x < size.width, x + camera.scale > 0 else { continue }
            var world = context
            world.translateBy(x: x, y: origin.y)
            world.scaleBy(x: camera.scale, y: camera.scale)
            world.fill(paths.land, with: .color(land), style: FillStyle(eoFill: true))
            world.stroke(paths.countryEdges, with: .color(boundary), lineWidth: 0.8 / camera.scale)
        }

        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 12)
        var occupied = avoiding + [CGRect(x: 0, y: size.height - 56, width: size.width, height: 56)]
        let rank = camera.scale < 1_000 ? 0 : camera.scale < 4_000 ? 2 : camera.scale < 60_000 ? 5 : 10
        var drawn = 0
        for city in OfflineMapAtlas.bundled.cities {
            guard city.rank <= rank, drawn < 14 else { break }
            let point = camera.screen(OfflineMapCamera.project(city.coordinate), in: size)
            guard bounds.contains(point) else { continue }
            let label = context.resolve(Text(verbatim: city.names.display(in: locale)).font(.system(size: 10, weight: .medium))
                .foregroundColor(theme.foreground.opacity(0.84)))
            let measured = label.measure(in: size)
            let frame = CGRect(x: point.x + 5, y: point.y - measured.height / 2, width: measured.width, height: measured.height)
            let area = frame.union(CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)).insetBy(dx: -3, dy: -3)
            guard bounds.contains(area), !occupied.contains(where: { $0.intersects(area) }) else { continue }
            context.draw(label, at: CGPoint(x: frame.minX, y: frame.midY), anchor: .leading)
            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.3, y: point.y - 1.3, width: 2.6, height: 2.6)),
                         with: .color(theme.foreground.opacity(0.62)))
            occupied.append(area)
            drawn += 1
        }
    }
}
