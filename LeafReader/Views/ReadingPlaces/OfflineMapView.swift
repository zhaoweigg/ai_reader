import CoreLocation
import SwiftUI

struct OfflineMapPin: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let radius: CLLocationDistance
    let title: String
    var subtitle: String? = nil
    var emphasis = false
    var accessibilityValue: String? = nil
}

enum OfflineMapViewport: Equatable {
    case pins, world, place(String)
}

/// An offline, streetless map. Owners of this view provide the equivalent list of places.
struct OfflineMapView: View {
    let pins: [OfflineMapPin]
    var selectedID: String? = nil
    var initialViewport: OfflineMapViewport = .pins
    var language = OfflineMapLanguage.preferred
    /// Optionally change what is drawn at this scale. Camera fitting still uses the original areas.
    var pinsAtScale: ((Double) -> [OfflineMapPin])? = nil
    var savedCamera: Binding<OfflineMapCamera?>? = nil
    let onSelect: (String) -> Void

    @Environment(\.leafTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localCamera: OfflineMapCamera?
    @State private var dragOffset: CGSize = .zero
    @State private var magnification: CGFloat = 1
    @GestureState private var isDragging = false
    @GestureState private var isMagnifying = false

    private var validPins: [OfflineMapPin] {
        pins.filter(isValid)
    }

    private func isValid(_ pin: OfflineMapPin) -> Bool {
        CLLocationCoordinate2DIsValid(pin.coordinate) && pin.radius.isFinite
            && (0...OfflineMapCamera.circumference / 2).contains(pin.radius)
    }
    private var cameraPosition: Binding<OfflineMapCamera?> { savedCamera ?? $localCamera }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let camera = cameraPosition.wrappedValue ?? startingCamera(in: size)
            let visiblePins = pinsAtScale?(camera.metresPerPoint).filter(isValid) ?? validPins
            let markers = layoutPins(visiblePins, camera: camera, size: size)
            let outline = RoundedRectangle(cornerRadius: OfflineMapHitView.cornerRadius, style: .circular)
            OfflineMapTouchHost {
                mapContent(markers: markers, camera: camera, size: size)
                    .simultaneousGesture(pan(in: size))
                    .simultaneousGesture(pinch(in: size))
                    .clipShape(outline)
                    .overlay { outline.strokeBorder(theme.foreground.opacity(0.15)).allowsHitTesting(false) }
            }
            .frame(width: size.width, height: size.height)
            .onChange(of: validPins.map(\.id)) { _, _ in cameraPosition.wrappedValue = startingCamera(in: size) }
            .onChange(of: initialViewport) { _, _ in cameraPosition.wrappedValue = startingCamera(in: size) }
            .onChange(of: isDragging) { _, active in if !active { dragOffset = .zero } }
            .onChange(of: isMagnifying) { _, active in if !active { magnification = 1 } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: language.text("Reading places map", "阅读地点地图", "閱讀地點地圖")))
        .accessibilityIdentifier("offlineReadingMap")
    }

    private func mapContent(markers: [Marker], camera: OfflineMapCamera, size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            Canvas { context, size in
                OfflineMapBackdrop.draw(context: context, size: size, camera: camera, theme: theme, locale: language.locale,
                                        avoiding: markers.flatMap { [$0.dot] + [$0.callout].compactMap { $0 } })
                for marker in markers {
                    drawArea(marker, camera: camera, context: context)
                }
            }
            .accessibilityHidden(true)
            .background(water)

            ForEach(markers.reversed()) { marker in
                if let callout = marker.callout {
                    Button { onSelect(marker.id) } label: { pinLabel(marker) }
                        .buttonStyle(.plain)
                        .frame(width: callout.width, height: callout.height)
                        .position(x: callout.midX, y: callout.midY)
                        .accessibilityHidden(true)
                }
                Button { onSelect(marker.id) } label: {
                    Circle()
                        .fill(theme.accent)
                        .overlay { Circle().strokeBorder(theme.surface, lineWidth: 1.5) }
                        .frame(width: 13, height: 13)
                        .padding(5)
                        .overlay {
                            if marker.pin.emphasis || marker.id == selectedID {
                                Circle().strokeBorder(theme.accent, lineWidth: 2)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .position(x: marker.dot.midX, y: marker.dot.midY)
                .accessibilityLabel(Text(verbatim: marker.pin.accessibilityValue == nil
                                         ? [marker.pin.title, marker.pin.subtitle].compactMap { $0 }.joined(separator: ", ")
                                         : marker.pin.title))
                .accessibilityValue(Text(verbatim: marker.pin.accessibilityValue ?? ""))
                .accessibilityHint(Text(verbatim: language.text("Shows this reading place", "显示此阅读地点", "顯示此閱讀地點")))
                .accessibilityAddTraits(marker.id == selectedID ? .isSelected : [])
                .accessibilityIdentifier("offlineMapPin-\(marker.pin.title)")
            }

            HStack(alignment: .bottom) {
                scaleBar(camera)
                Spacer(minLength: 6)
                mapControls(camera: camera, size: size)
            }.padding(10)
        }
    }

    private var water: Color {
        if theme.isDark { return Color(hex: "#192C39") }
        return Color(hex: theme == .paper || theme == .sepia ? "#DDE8E2" : "#DEE9ED")
    }

    private func startingCamera(in size: CGSize) -> OfflineMapCamera {
        switch initialViewport {
        case .world: return .world(size)
        case .pins: return .fit(validPins, in: size)
        case .place(let id):
            let focused = validPins.filter { $0.id == id }
            return .fit(focused.isEmpty ? validPins : focused, in: size)
        }
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                let delta = CGSize(width: value.translation.width - dragOffset.width,
                                   height: value.translation.height - dragOffset.height)
                let camera = cameraPosition.wrappedValue ?? startingCamera(in: size)
                cameraPosition.wrappedValue = camera.moved(delta)
                dragOffset = value.translation
            }
    }

    private func pinch(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($isMagnifying) { _, active, _ in active = true }
            .onChanged { value in
                let anchor = CGPoint(x: value.startAnchor.x * size.width, y: value.startAnchor.y * size.height)
                let camera = cameraPosition.wrappedValue ?? startingCamera(in: size)
                cameraPosition.wrappedValue = camera.zoomed(by: value.magnification / magnification, around: anchor, in: size)
                magnification = value.magnification
            }
    }

    private func mapControls(camera: OfflineMapCamera, size: CGSize) -> some View {
        HStack(spacing: 0) {
            control("plus", title: language.text("Zoom in", "放大", "放大"), id: "offlineMapZoomIn") {
                setCamera(camera.zoomed(by: 2, around: CGPoint(x: size.width / 2, y: size.height / 2), in: size))
            }
            .disabled(camera.scale >= OfflineMapCamera.maximumScale)
            control("minus", title: language.text("Zoom out", "缩小", "縮小"), id: "offlineMapZoomOut") {
                setCamera(camera.zoomed(by: 0.5, around: CGPoint(x: size.width / 2, y: size.height / 2), in: size))
            }
            .disabled(camera.scale <= OfflineMapCamera.world(size).scale)
            control("arrow.up.left.and.arrow.down.right", title: language.text("Fit all places", "显示所有地点", "顯示所有地點"), id: "offlineMapFit") {
                setCamera(.fit(validPins, in: size))
            }
            .disabled(validPins.isEmpty)
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(theme.foreground)
    }

    private func control(_ symbol: String, title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier(id)
    }

    private func setCamera(_ next: OfflineMapCamera) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { cameraPosition.wrappedValue = next }
    }

    private func scaleBar(_ camera: OfflineMapCamera) -> some View {
        let limit = camera.metresPerPoint * 79
        let exponent = pow(10, floor(log10(limit)))
        let metres = ([5.0, 2.0, 1.0].first { $0 * exponent <= limit } ?? 1) * exponent
        let unit = metres >= 1_000 ? language.text("km", "公里", "公里") : language.text("m", "米", "公尺")
        let value = Int(metres >= 1_000 ? metres / 1_000 : metres).formatted(.number.locale(language.locale))
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(value) \(unit)").font(.caption2.monospacedDigit().weight(.medium))
            Rectangle().frame(width: metres / camera.metresPerPoint, height: 2)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 7))
        .foregroundStyle(theme.foreground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: language.text("Map scale", "地图比例尺", "地圖比例尺")))
        .accessibilityValue(Text(verbatim: "\(value) \(unit)"))
        .accessibilityIdentifier("offlineMapScale")
    }

    private struct Marker: Identifiable {
        let pin: OfflineMapPin
        let dot: CGRect
        let callout: CGRect?
        var id: String { pin.id }
    }

    private func layoutPins(_ pins: [OfflineMapPin], camera: OfflineMapCamera, size: CGSize) -> [Marker] {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
        let controls = CGRect(x: 0, y: size.height - 56, width: size.width, height: 56)
        let visible = pins.compactMap { pin -> (pin: OfflineMapPin, point: CGPoint)? in
            let point = camera.screen(OfflineMapCamera.project(pin.coordinate), in: size)
            return bounds.contains(point) ? (pin: pin, point: point) : nil
        }
        let ordered = visible.filter { $0.pin.id == selectedID }
            + visible.filter { $0.pin.id != selectedID && $0.pin.emphasis }
            + visible.filter { $0.pin.id != selectedID && !$0.pin.emphasis }
        var occupied = visible.map { centeredRect(at: $0.point, width: 24, height: 24) } + [controls]
        return ordered.map { pin, point in
            let width = max(60, min(140, CGFloat(max(pin.title.count, pin.subtitle?.count ?? 0)) * 9 + 16))
            let height: CGFloat = pin.subtitle == nil ? 32 : 42
            let label = Self.calloutFrame(size: CGSize(width: width, height: height), near: point, in: bounds, avoiding: occupied)
            if let label { occupied.append(label) }
            return Marker(pin: pin, dot: centeredRect(at: point, width: 23, height: 23), callout: label)
        }
    }

    static func calloutFrame(size: CGSize, near point: CGPoint, in bounds: CGRect, avoiding occupied: [CGRect]) -> CGRect? {
        guard size.width <= bounds.width, size.height <= bounds.height else { return nil }
        let gap: CGFloat = 17
        let origins = [
            CGPoint(x: point.x - size.width / 2, y: point.y - size.height - gap),
            CGPoint(x: point.x - size.width / 2, y: point.y + gap),
            CGPoint(x: point.x + gap, y: point.y - size.height / 2),
            CGPoint(x: point.x - size.width - gap, y: point.y - size.height / 2),
        ]
        return origins.lazy.map { origin in
            // Shift an edge callout inside the map, then apply the same pin and control clearance.
            CGRect(x: min(max(origin.x, bounds.minX), bounds.maxX - size.width),
                   y: min(max(origin.y, bounds.minY), bounds.maxY - size.height),
                   width: size.width, height: size.height)
        }.first { label in
            !occupied.contains { $0.insetBy(dx: -3, dy: -3).intersects(label) }
        }
    }

    private func centeredRect(at point: CGPoint, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    }

    private func pinLabel(_ marker: Marker) -> some View {
        let selected = marker.id == selectedID || marker.pin.emphasis
        return VStack(spacing: 1) {
            Text(verbatim: marker.pin.title).font(.caption.weight(.semibold))
            if let subtitle = marker.pin.subtitle {
                Text(verbatim: subtitle).font(.caption2).foregroundStyle(theme.foreground.opacity(0.78))
            }
        }
        .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.horizontal, 7).frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(theme.foreground)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? theme.accent : theme.foreground.opacity(0.16)) }
    }

    private func drawArea(_ marker: Marker, camera: OfflineMapCamera, context: GraphicsContext) {
        let radius = camera.radius(marker.pin)
        guard radius >= 1 else { return }
        let shape = Path(ellipseIn: centeredRect(at: CGPoint(x: marker.dot.midX, y: marker.dot.midY),
                                                width: radius * 2, height: radius * 2))
        context.fill(shape, with: .color(theme.accent.opacity(0.18)))
        context.stroke(shape, with: .color(theme.accent), lineWidth: 1)
    }
}
