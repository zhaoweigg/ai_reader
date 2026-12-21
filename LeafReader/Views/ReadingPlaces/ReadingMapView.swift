import MapKit
import SwiftUI

struct ReadingMapPin: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let radius: CLLocationDistance
    let title: String
    var subtitle: String? = nil
    var emphasis = false
    var accessibilityValue: String? = nil
    /// The title is a place name ("Bothell") that Apple's map prints itself, near but never on
    /// the pin. It shows only while the pin is selected or lit; a reader's own name ("Home")
    /// always shows. The pin is still announced and found by its title.
    var titleIsMapName = false
}

enum ReadingMapViewport: Equatable {
    case pins, world, place(String)
}

/// Reading places on Apple's map. Apple loads the tiles for the area on screen; no place,
/// pin or coordinate of the reading log is sent anywhere. Owners of this view provide the
/// equivalent list of places.
struct ReadingMapView: View {
    let pins: [ReadingMapPin]
    var selectedID: String? = nil
    var initialViewport: ReadingMapViewport = .pins
    var language = OfflineMapLanguage.preferred
    /// Optionally change what is drawn at this scale (metres per point). Fitting still uses the original areas.
    var pinsAtScale: ((Double) -> [ReadingMapPin])? = nil
    var savedCamera: Binding<ReadingMapCamera?>? = nil
    /// A still map (Book journey): the area it opens on stays, with no controls, gestures or pin taps.
    var still = false
    var onEvent: ((ReadingMapCanvas.Event) -> Void)? = nil
    /// Book journey: the moves it asks for, its reading-order arcs and the pin that warms.
    var move: ReadingMapMove? = nil
    var arcs: [ReadingMapArc] = []
    var glow: ReadingMapGlow? = nil
    let onSelect: (String) -> Void

    @Environment(\.leafTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The area the map really shows, as MapKit reports it once a move settles.
    @State private var camera: ReadingMapCamera
    @State private var request: ReadingMapCanvas.Request
    @State private var width: CGFloat = 0

    init(pins: [ReadingMapPin], selectedID: String? = nil, initialViewport: ReadingMapViewport = .pins,
         language: OfflineMapLanguage = .preferred, pinsAtScale: ((Double) -> [ReadingMapPin])? = nil,
         savedCamera: Binding<ReadingMapCamera?>? = nil, still: Bool = false,
         onEvent: ((ReadingMapCanvas.Event) -> Void)? = nil, move: ReadingMapMove? = nil, arcs: [ReadingMapArc] = [],
         glow: ReadingMapGlow? = nil, onSelect: @escaping (String) -> Void) {
        self.pins = pins
        self.selectedID = selectedID
        self.initialViewport = initialViewport
        self.language = language
        self.pinsAtScale = pinsAtScale
        self.savedCamera = savedCamera
        self.still = still
        self.onEvent = onEvent
        self.move = move
        self.arcs = arcs
        self.glow = glow
        self.onSelect = onSelect
        let start = savedCamera?.wrappedValue ?? Self.startingCamera(initialViewport, pins: pins.filter(Self.isValid))
        _camera = State(initialValue: start)
        _request = State(initialValue: ReadingMapCanvas.Request(camera: start, animated: false))
    }

    static let cornerRadius: CGFloat = ReadingMapHitView.cornerRadius

    private static func isValid(_ pin: ReadingMapPin) -> Bool {
        CLLocationCoordinate2DIsValid(pin.coordinate) && pin.radius.isFinite && (0...20_000_000).contains(pin.radius)
    }

    private var validPins: [ReadingMapPin] { pins.filter(Self.isValid) }

    private static func startingCamera(_ viewport: ReadingMapViewport, pins: [ReadingMapPin]) -> ReadingMapCamera {
        switch viewport {
        case .world: return .world(around: pins)
        case .pins: return .fit(pins)
        case .place(let id):
            let focused = pins.filter { $0.id == id }
            return .fit(focused.isEmpty ? pins : focused)
        }
    }

    var body: some View {
        let metresPerPoint = camera.metresPerPoint(width: width)
        let shown = (pinsAtScale.map { $0(metresPerPoint) } ?? pins).filter(Self.isValid)
        let outline = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular)
        ReadingMapTouchHost {
            ReadingMapCanvas(pins: shown, selectedID: selectedID, accent: UIColor(theme.accent), isDark: theme.isDark,
                             request: request, language: language, interactive: !still, onEvent: onEvent,
                             arcs: arcs, glow: glow, onSelect: onSelect) { settled in
                camera = settled
                savedCamera?.wrappedValue = settled
            }
            .overlay(alignment: .top) {
                HStack(alignment: .top) {
                    scaleBar(metresPerPoint)
                    Spacer(minLength: 6)
                    if !still { controls }
                }.padding(10)
            }
            .clipShape(outline)
            .overlay { outline.strokeBorder(theme.foreground.opacity(0.15)).allowsHitTesting(false) }
            // Apple's standard light map for the light themes, its dark map for Night and Black.
            .environment(\.colorScheme, theme.isDark ? .dark : .light)
        }
        .background { GeometryReader { geometry in Color.clear.onAppear { width = geometry.size.width }
            .onChange(of: geometry.size.width) { _, new in width = new } } }
        .onChange(of: validPins.map(\.id)) { _, _ in show(Self.startingCamera(initialViewport, pins: validPins), animated: false) }
        .onChange(of: initialViewport) { _, viewport in show(Self.startingCamera(viewport, pins: validPins), animated: false) }
        .onChange(of: move) { _, move in
            if let move { request = ReadingMapCanvas.Request(camera: move.camera, animated: move.deadline != nil, deadline: move.deadline) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: language.text("Reading places map", "阅读地点地图", "閱讀地點地圖")))
        .accessibilityIdentifier("readingMap")
    }

    private var controls: some View {
        HStack(spacing: 0) {
            control("plus", title: language.text("Zoom in", "放大", "放大"), id: "readingMapZoomIn") {
                show(camera.zoomed(by: 2), animated: true)
            }
            control("minus", title: language.text("Zoom out", "缩小", "縮小"), id: "readingMapZoomOut") {
                let next = camera.zoomed(by: 0.5)
                show(next.isWorld ? .world : next, animated: true)
            }
            .disabled(camera.isWorld)
            control("arrow.up.left.and.arrow.down.right", title: language.text("Fit all places", "显示所有地点", "顯示所有地點"),
                    id: "readingMapFit") {
                show(.fit(validPins), animated: true)
            }
            .disabled(validPins.isEmpty)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(theme.foreground)
        // The 44-point buttons keep their symbols inside them at the largest text sizes.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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

    private func show(_ next: ReadingMapCamera, animated: Bool) {
        request = ReadingMapCanvas.Request(camera: next, animated: animated && !reduceMotion)
    }

    private func scaleBar(_ metresPerPoint: Double) -> some View {
        let limit = metresPerPoint.isFinite ? metresPerPoint * 79 : 1_000
        let exponent = pow(10, floor(log10(max(limit, 1))))
        let metres = ([5.0, 2.0, 1.0].first { $0 * exponent <= limit } ?? 1) * exponent
        let unit = metres >= 1_000 ? language.text("km", "公里", "公里") : language.text("m", "米", "公尺")
        let value = Int(metres >= 1_000 ? metres / 1_000 : metres).formatted(.number.locale(language.locale))
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(value) \(unit)").font(.caption2.monospacedDigit().weight(.medium))
            Rectangle().frame(width: metresPerPoint.isFinite ? metres / metresPerPoint : 40, height: 2)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .foregroundStyle(theme.foreground)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: language.text("Map scale", "地图比例尺", "地圖比例尺")))
        .accessibilityValue(Text(verbatim: "\(value) \(unit)"))
        .accessibilityIdentifier("readingMapScale")
    }
}

/// What the map shares, in the words of the setup and privacy screens.
enum ReadingMapPrivacy {
    static let sentence = "Maps come from Apple Maps, so Apple sees the area a map shows while it loads. Leaf never sends Apple your reading places."

    static func text(_ language: OfflineMapLanguage) -> String {
        language.text(sentence,
                      "地图来自 Apple 地图，加载时 Apple 会看到地图所显示的区域。Leaf 从不把你的阅读地点发送给 Apple。",
                      "地圖來自 Apple 地圖，載入時 Apple 會看到地圖所顯示的區域。Leaf 從不把你的閱讀地點傳送給 Apple。")
    }
}
