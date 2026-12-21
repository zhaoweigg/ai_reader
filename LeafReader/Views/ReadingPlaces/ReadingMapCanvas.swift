import MapKit
import SwiftUI

/// Apple's map with Leaf's pins and area circles. MapKit loads the tiles for the area on
/// screen; nothing here sends a coordinate anywhere else.
struct ReadingMapCanvas: UIViewRepresentable {
    /// A move the screen asked for. A new id moves the map even to the same area again.
    struct Request: Equatable {
        var id = UUID()
        let camera: ReadingMapCamera
        let animated: Bool
        /// A glide that must arrive by then (Book journey); too late, and the map shows where it ends.
        var deadline: Date? = nil
    }

    let pins: [ReadingMapPin]
    let selectedID: String?
    let accent: UIColor
    let isDark: Bool
    let request: Request
    let language: OfflineMapLanguage
    /// False for a still map (Book journey): no panning, zooming or pin taps.
    var interactive = true
    /// What MapKit reports about loading the map, for a screen that must notice a map that
    /// never arrives (Book journey).
    var onEvent: ((Event) -> Void)? = nil
    /// Book journey's reading-order arcs and the pin that warms as a visit arrives.
    var arcs: [ReadingMapArc] = []
    var glow: ReadingMapGlow? = nil
    let onSelect: (String) -> Void
    let onSettle: (ReadingMapCamera) -> Void

    enum Event: Equatable { case created, loading, loaded, failed }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = LaidOutMapView()
        map.onLayout = { [weak coordinator = context.coordinator] map in coordinator?.laidOut(map) }
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsUserLocation = false
        map.pointOfInterestFilter = .excludingAll
        map.register(PinView.self, forAnnotationViewWithReuseIdentifier: PinView.reuse)
        map.accessibilityLabel = language.text("Map", "地图", "地圖")
        let onEvent = onEvent
        DispatchQueue.main.async { onEvent?(.created) }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        // Apple's standard light map for the light themes, its dark map for the dark ones.
        map.overrideUserInterfaceStyle = isDark ? .dark : .light
        map.isUserInteractionEnabled = interactive
        coordinator.sync(pins, on: map)
        coordinator.sync(arcs, on: map)
        if coordinator.appliedRequest != request.id {
            coordinator.appliedRequest = request.id
            // Before layout the map has no size to fit an area to; it is applied once it has.
            if map.bounds.isEmpty { coordinator.pendingRequest = request }
            else { coordinator.apply(request, to: map) }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: ReadingMapCanvas?
        var appliedRequest: UUID?
        var pendingRequest: Request?
        private var annotations: [String: PinAnnotation] = [:]
        private var circles: [String: (circle: MKCircle, radius: Double, latitude: Double, longitude: Double)] = [:]
        private var circleColor: UIColor?
        private var arcs: [String: (line: ArcLine, arc: ReadingMapArc)] = [:]
        private var drawing: CADisplayLink?
        private weak var drawingMap: MKMapView?

        deinit { drawing?.invalidate() }

        func apply(_ request: Request, to map: MKMapView) {
            let region = map.regionThatFits(request.camera.region)
            if let deadline = request.deadline {
                let left = deadline.timeIntervalSinceNow
                if left > BookJourneyMotion.tooLateToMove {
                    // MapKit's own move, at the glide's pace.
                    UIView.animate(withDuration: left, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                        map.setRegion(region, animated: true)
                    }
                    return
                }
                map.setRegion(region, animated: false)
                settle(map)
                return
            }
            map.setRegion(region, animated: request.animated)
            if !request.animated { settle(map) }
        }

        /// The reading-order arcs: added, restyled or removed to match, each drawn on over its window.
        func sync(_ wanted: [ReadingMapArc], on map: MKMapView) {
            let ids = Set(wanted.map(\.id))
            for (id, entry) in arcs where !ids.contains(id) || wanted.first(where: { $0.id == id })?.sameEnds(as: entry.arc) == false {
                map.removeOverlay(entry.line)
                arcs[id] = nil
            }
            for arc in wanted {
                if let entry = arcs[arc.id] {
                    arcs[arc.id] = (entry.line, arc)
                    if entry.arc != arc, let renderer = map.renderer(for: entry.line) as? MKPolylineRenderer { style(renderer, arc) }
                } else {
                    let line = ArcLine.curve(arc)
                    arcs[arc.id] = (line, arc)
                    map.addOverlay(line, level: .aboveLabels)
                }
            }
            let now = Date()
            if wanted.contains(where: { ($0.draw?.end ?? .distantPast) > now }) {
                drawingMap = map
                if drawing == nil {
                    let link = CADisplayLink(target: self, selector: #selector(drawArcs))
                    link.add(to: .main, forMode: .common)
                    drawing = link
                }
            }
        }

        private func style(_ renderer: MKPolylineRenderer, _ arc: ReadingMapArc) {
            let accent = parent?.accent ?? .tintColor
            renderer.strokeColor = accent.withAlphaComponent(arc.strong ? 0.95 : 0.4)
            renderer.lineWidth = arc.strong ? 3 : 2
            renderer.lineCap = .round
            renderer.strokeEnd = arc.drawn(at: Date())
            renderer.setNeedsDisplay()
        }

        @objc private func drawArcs() {
            let now = Date()
            var drawingAny = false
            for entry in arcs.values {
                guard let draw = entry.arc.draw else { continue }
                if draw.end > now { drawingAny = true }
                if let map = drawingMap, let renderer = map.renderer(for: entry.line) as? MKPolylineRenderer,
                   renderer.strokeEnd != entry.arc.drawn(at: now) {
                    renderer.strokeEnd = entry.arc.drawn(at: now)
                    renderer.setNeedsDisplay()
                }
            }
            if !drawingAny { drawing?.invalidate(); drawing = nil }
        }

        func sync(_ pins: [ReadingMapPin], on map: MKMapView) {
            guard let parent else { return }
            let ids = Set(pins.map(\.id))
            let gone = annotations.filter { !ids.contains($0.key) }
            map.removeAnnotations(gone.map(\.value))
            gone.keys.forEach { annotations[$0] = nil }
            let highlighted = pins.contains { $0.id == parent.selectedID || $0.emphasis }
            for pin in pins {
                let style = PinAnnotation.Style(selected: pin.id == parent.selectedID, emphasis: pin.emphasis,
                                                dimmed: highlighted && pin.id != parent.selectedID && !pin.emphasis)
                if let existing = annotations[pin.id] {
                    let moved = existing.coordinate.latitude != pin.coordinate.latitude
                        || existing.coordinate.longitude != pin.coordinate.longitude
                    existing.update(pin, style: style)
                    if moved { existing.coordinate = pin.coordinate }
                    if let view = map.view(for: existing) as? PinView { view.configure(parent: parent) }
                } else {
                    let annotation = PinAnnotation(pin, style: style)
                    annotations[pin.id] = annotation
                    map.addAnnotation(annotation)
                }
            }

            // The recorded uncertainty around each place.
            let recolor = circleColor != parent.accent
            circleColor = parent.accent
            for (id, entry) in circles {
                let pin = pins.first { $0.id == id }
                if recolor || pin == nil || pin?.radius != entry.radius
                    || pin?.coordinate.latitude != entry.latitude || pin?.coordinate.longitude != entry.longitude {
                    map.removeOverlay(entry.circle)
                    circles[id] = nil
                }
            }
            for pin in pins where circles[pin.id] == nil && pin.radius > 0 {
                let circle = MKCircle(center: pin.coordinate, radius: pin.radius)
                circles[pin.id] = (circle, pin.radius, pin.coordinate.latitude, pin.coordinate.longitude)
                map.addOverlay(circle, level: .aboveRoads)
            }

            if let pending = pendingRequest, !map.bounds.isEmpty {
                pendingRequest = nil
                apply(pending, to: map)
            }
        }

        private func settle(_ map: MKMapView) {
            guard !map.bounds.isEmpty else { return }
            let region = map.region
            DispatchQueue.main.async { [weak self] in self?.parent?.onSettle(ReadingMapCamera(region)) }
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            settle(map)
        }

        func mapViewWillStartLoadingMap(_ map: MKMapView) { parent?.onEvent?(.loading) }
        func mapViewDidFinishLoadingMap(_ map: MKMapView) { parent?.onEvent?(.loaded) }
        func mapViewDidFailLoadingMap(_ map: MKMapView, withError error: Error) { parent?.onEvent?(.failed) }

        func laidOut(_ map: MKMapView) {
            if let pending = pendingRequest, !map.bounds.isEmpty {
                pendingRequest = nil
                apply(pending, to: map)
            }
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation is PinAnnotation, let parent else { return nil }
            let view = map.dequeueReusableAnnotationView(withIdentifier: PinView.reuse, for: annotation) as? PinView
            view?.configure(parent: parent)
            return view
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let line = overlay as? ArcLine {
                let renderer = MKPolylineRenderer(polyline: line)
                if let arc = arcs[line.arcID]?.arc { style(renderer, arc) }
                return renderer
            }
            guard let circle = overlay as? MKCircle else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKCircleRenderer(circle: circle)
            let accent = parent?.accent ?? .tintColor
            renderer.fillColor = accent.withAlphaComponent(0.16)
            renderer.strokeColor = accent
            renderer.lineWidth = 1
            return renderer
        }

        func mapView(_ map: MKMapView, didSelect annotation: MKAnnotation) {
            // Leaf keeps its own selection, so a second tap on the same pin still reports.
            map.deselectAnnotation(annotation, animated: false)
            guard let pin = annotation as? PinAnnotation else { return }
            parent?.onSelect(pin.id)
        }
    }

    /// Reports its first real size, so the starting area can be fitted to it.
    final class LaidOutMapView: MKMapView {
        var onLayout: ((MKMapView) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }

    final class PinAnnotation: NSObject, MKAnnotation {
        struct Style: Equatable { var selected = false, emphasis = false, dimmed = false }

        let id: String
        @objc dynamic var coordinate: CLLocationCoordinate2D
        private(set) var title: String?
        private(set) var subtitle: String?
        private(set) var accessibilityText = ""
        private(set) var accessibilityDetail = ""
        private(set) var titleIsMapName = false
        private(set) var style = Style()

        init(_ pin: ReadingMapPin, style: Style) {
            id = pin.id
            coordinate = pin.coordinate
            super.init()
            update(pin, style: style)
        }

        func update(_ pin: ReadingMapPin, style: Style) {
            title = pin.title
            subtitle = pin.subtitle
            accessibilityText = pin.accessibilityValue == nil
                ? [pin.title, pin.subtitle].compactMap { $0 }.joined(separator: ", ") : pin.title
            accessibilityDetail = pin.accessibilityValue ?? ""
            titleIsMapName = pin.titleIsMapName
            self.style = style
        }
    }

    /// A reading-order arc as MapKit draws it.
    final class ArcLine: MKPolyline {
        private(set) var arcID = ""

        /// A gentle curve between the two pins, bowing to the right of the way it was travelled
        /// (north on a westward trip), so the way back bows the other way.
        static func curve(_ arc: ReadingMapArc) -> ArcLine {
            let start = MKMapPoint(arc.from)
            var end = MKMapPoint(arc.to)
            let world = MKMapSize.world.width
            if end.x - start.x > world / 2 { end.x -= world } else if start.x - end.x > world / 2 { end.x += world }
            let dx = end.x - start.x, dy = end.y - start.y
            let control = MKMapPoint(x: (start.x + end.x) / 2 - dy * 0.22, y: (start.y + end.y) / 2 + dx * 0.22)
            let points = (0...48).map { index -> MKMapPoint in
                let t = Double(index) / 48, u = 1 - t
                return MKMapPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                                  y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
            }
            let line = ArcLine(points: points, count: points.count)
            line.arcID = arc.id
            return line
        }
    }

    final class PinView: MKMarkerAnnotationView {
        static let reuse = "readingPlace"
        /// The soft amber light behind a pin as a Book journey visit arrives. It never loops.
        private let glowLayer: CAGradientLayer = {
            let layer = CAGradientLayer()
            layer.type = .radial
            let amber = UIColor(red: 1, green: 0.7, blue: 0.24, alpha: 1)
            layer.colors = [amber.withAlphaComponent(0.85).cgColor, amber.withAlphaComponent(0.4).cgColor, amber.withAlphaComponent(0).cgColor]
            layer.locations = [0, 0.45, 1]
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.opacity = 0
            return layer
        }()
        private var shownGlow: UUID?

        override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
            super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
            layer.insertSublayer(glowLayer, at: 0)
        }
        required init?(coder: NSCoder) {
            super.init(coder: coder)
            layer.insertSublayer(glowLayer, at: 0)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let side: CGFloat = 120
            CATransaction.begin(); CATransaction.setDisableActions(true)
            glowLayer.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            CATransaction.commit()
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            showGlow(nil)
        }

        /// Plays `glow` once if it is this pin's and has not ended; anything else puts the light out.
        func showGlow(_ glow: ReadingMapGlow?) {
            guard glow?.id != shownGlow else { return }
            shownGlow = glow?.id
            glowLayer.removeAllAnimations()
            glowLayer.opacity = 0
            guard let glow else { return }
            let now = Date()
            // Too late (rendering fell behind): no glow at all, never a late one.
            guard glow.end > now, glow.end > glow.start else { return }
            let length = glow.end.timeIntervalSince(glow.start)
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.values = [0, 1, 0]
            animation.keyTimes = [0, NSNumber(value: glow.peak.timeIntervalSince(glow.start) / length), 1]
            animation.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
            animation.duration = length
            let wait = glow.start.timeIntervalSince(now)
            if wait > 0 { animation.beginTime = glowLayer.convertTime(CACurrentMediaTime(), from: nil) + wait }
            else { animation.timeOffset = -wait }
            animation.fillMode = .both
            animation.isRemovedOnCompletion = true
            glowLayer.add(animation, forKey: "glow")
        }

        func configure(parent: ReadingMapCanvas) {
            guard let pin = annotation as? PinAnnotation else { return }
            let style = pin.style
            let highlighted = style.selected || style.emphasis
            markerTintColor = style.dimmed ? parent.accent.withAlphaComponent(0.45) : parent.accent
            glyphImage = UIImage(systemName: "book.fill")
            // MapKit places the title under the marker and hides it where it would collide. A town's
            // name is on Apple's map already, so at rest the pin does not print it a second time.
            titleVisibility = highlighted ? .visible : pin.titleIsMapName ? .hidden : .adaptive
            subtitleVisibility = highlighted ? .visible : .hidden
            // Every reading place stays on the map; only titles give way where they collide.
            displayPriority = .required
            zPriority = style.selected ? .max : highlighted ? .defaultSelected : .defaultUnselected
            canShowCallout = false
            isAccessibilityElement = true
            accessibilityLabel = pin.accessibilityText
            accessibilityValue = pin.accessibilityDetail
            accessibilityHint = parent.language.text("Shows this reading place", "显示此阅读地点", "顯示此閱讀地點")
            accessibilityTraits = style.selected ? [.button, .selected] : .button
            accessibilityIdentifier = "readingMapPin-\(pin.title ?? "")"
            showGlow(parent.glow?.pinID == pin.id ? parent.glow : nil)
        }

        override func prepareForDisplay() {
            super.prepareForDisplay()
            // MapKit resets these when it shows a reused view; keep Leaf's.
            if let pin = annotation as? PinAnnotation {
                accessibilityIdentifier = "readingMapPin-\(pin.title ?? "")"
                accessibilityTraits = pin.style.selected ? [.button, .selected] : .button
            }
        }
    }
}

/// One reading-order arc on a Book journey map.
struct ReadingMapArc: Equatable {
    let id: String
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    /// The arc this visit drew; earlier arcs are faint.
    let strong: Bool
    /// Drawn on over this stretch of time; nil is already drawn.
    let draw: (start: Date, end: Date)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.sameEnds(as: rhs) && lhs.strong == rhs.strong
            && lhs.draw?.start == rhs.draw?.start && lhs.draw?.end == rhs.draw?.end
    }

    func sameEnds(as other: Self) -> Bool {
        from.latitude == other.from.latitude && from.longitude == other.from.longitude
            && to.latitude == other.to.latitude && to.longitude == other.to.longitude
    }

    /// How much of the arc shows at `date`: 0…1.
    func drawn(at date: Date) -> CGFloat {
        guard let draw else { return 1 }
        let length = draw.end.timeIntervalSince(draw.start)
        guard length > 0 else { return 1 }
        let linear = min(1, max(0, date.timeIntervalSince(draw.start) / length))
        return CGFloat(linear * linear * (3 - 2 * linear))
    }
}

/// The pin that warms once as a Book journey visit arrives: up from `start`, brightest at
/// `peak`, gone at `end`.
struct ReadingMapGlow: Equatable {
    let id: UUID
    let pinID: String
    let start: Date
    let peak: Date
    let end: Date
}
