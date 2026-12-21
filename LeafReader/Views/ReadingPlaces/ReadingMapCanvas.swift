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
    let onSelect: (String) -> Void
    let onSettle: (ReadingMapCamera) -> Void

    enum Event: Equatable { case created, loaded, failed }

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

        func apply(_ request: Request, to map: MKMapView) {
            map.setRegion(map.regionThatFits(request.camera.region), animated: request.animated)
            if !request.animated { settle(map) }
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

    final class PinView: MKMarkerAnnotationView {
        static let reuse = "readingPlace"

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
