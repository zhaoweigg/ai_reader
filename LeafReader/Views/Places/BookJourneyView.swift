import MapKit
import SwiftUI

/// The Book journey screen: one book's visits replayed in the page's order. The map glides from
/// city to city and draws the reading order while each visit's chapters turn in
/// (`BookJourneyMotion`). Opened only from the book's Where I read page, and silent. It writes
/// nothing and changes nothing about the book.
struct BookJourneyScreen: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @Environment(\.readingPlacesPrivacy) private var privacy
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var player: BookJourneyPlayer
    /// × (`finished` false) or Done (`finished` true).
    let close: (_ finished: Bool) -> Void

    /// Reduce Motion, VoiceOver and the accessibility text sizes play one visit per tap.
    static func wantsManual(reduceMotion: Bool, voiceOver: Bool, typeSize: DynamicTypeSize) -> Bool {
        var manual = reduceMotion || voiceOver || typeSize.isAccessibilitySize
        #if DEBUG
        manual = manual || UITesting.flag(.journeyManual)
        #endif
        return manual
    }
    private var wantsManual: Bool { Self.wantsManual(reduceMotion: reduceMotion, voiceOver: voiceOver, typeSize: typeSize) }

    var body: some View {
        BookJourneyPlayerView(player: player, close: close)
            .readingPlacesPrivacyShield()
            .background { if let privacy { BookJourneyPrivacyPause(session: privacy, player: player) } }
            .onAppear {
                player.start()
                #if DEBUG
                UITestJourneyPlayback.begin(player: player, journal: journal, session: privacy)
                #endif
            }
            .onDisappear { player.stop() }
            .onChange(of: wantsManual) { _, manual in player.setManual(manual) }
            .onChange(of: scenePhase) { _, phase in if phase != .active { player.cover() } }
            // A hide, delete, restore or rename drops stale frames at once.
            .onChange(of: journal.contents) { _, _ in refresh() }
            .onChange(of: journal.isAvailable) { _, _ in refresh() }
            .onChange(of: player.isGone) { _, gone in if gone { close(false) } }
    }

    private func refresh() {
        player.update(BookJourney.load(edition: player.journey.edition, journal: journal, library: library))
    }
}

/// Pauses the run whenever the privacy cover comes up: locked, another app in front, or the
/// screen recorded or mirrored.
private struct BookJourneyPrivacyPause: View {
    @ObservedObject var session: ReadingPlacesPrivacySession
    let player: BookJourneyPlayer
    var body: some View {
        Color.clear
            .onChange(of: session.state.visibility) { _, visibility in if visibility != .visible { player.cover() } }
            .accessibilityHidden(true)
    }
}

struct BookJourneyPlayerView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ObservedObject var player: BookJourneyPlayer
    let close: (_ finished: Bool) -> Void

    private var journey: BookJourney { player.journey }
    private var book: Book? { journey.bookID.flatMap(library.book) }
    private var isLandscape: Bool { verticalSizeClass == .compact }
    /// The map's height: about a third of the screen, so the tiles and the controls fit with it
    /// on a smaller phone; less at the accessibility sizes, where the words need the room.
    private func stageHeight(_ screen: CGFloat) -> CGFloat {
        let share: CGFloat = typeSize.isAccessibilitySize ? 0.24 : 0.3
        return min(280, max(180, (screen * share).rounded()))
    }
    @State private var screenHeight: CGFloat = 800

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if isLandscape {
                HStack(alignment: .top, spacing: 20) {
                    stage(height: nil).frame(maxWidth: .infinity, maxHeight: .infinity)
                    VStack(spacing: 0) {
                        ScrollView { VStack(alignment: .leading, spacing: 16) { header; caption; tilesRow; progress } }
                        controls.padding(.top, 8)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20).padding(.bottom, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        stage(height: stageHeight(screenHeight))
                        caption
                        tilesRow
                        progress
                    }
                    .padding(.horizontal, 20).padding(.bottom, 12)
                }
                controls.padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .foregroundStyle(theme.foreground)
        .background(theme.canvas.ignoresSafeArea())
        .tint(theme.accent)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .animation(BookJourneyMotion.frameChange(manual: player.isManual), value: player.position)
        .overlay(alignment: .topLeading) { probe }
        .onChange(of: player.position) { _, _ in
            if voiceOver { AccessibilityNotification.Announcement(captionSentence).post() }
        }
        .accessibilityAction(.escape) { close(false) }
        // Contain, so the screen's identifier does not replace its buttons' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bookJourney")
    }

    // MARK: Top

    private var topBar: some View {
        ZStack {
            Text("journey.title").font(.headline).accessibilityAddTraits(.isHeader)
            HStack {
                Spacer()
                Button { close(false) } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(theme.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("journey.close"))
                .accessibilityIdentifier("journeyClose")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var header: some View {
        // At the accessibility sizes the title takes the whole width, with the badge under it.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        return layout {
            if let book {
                BookCover(book: book, coverURL: library.coverURL(book)).frame(width: 44).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: journey.title).font(.system(.title2, design: .serif).weight(.semibold))
                // On the last visit, the totals take the dates' place.
                if player.isAtEnd {
                    Text(verbatim: BookJourneyText.totals(journey)).font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                        .accessibilityIdentifier("journeyTotals")
                } else {
                    Text(verbatim: BookJourneyText.dayRange(journey)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !stacked { Spacer(minLength: 8) }
            if let badge {
                Text(badge).font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(theme.accent.opacity(0.14), in: Capsule())
                    .accessibilityIdentifier("journeyBadge")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("journeyHeader")
    }
    private var badge: LocalizedStringKey? {
        if player.isManual { return "journey.manual" }
        if !player.isPlaying, !player.isStill, !player.reachedEnd { return "journey.paused" }
        return nil
    }

    // MARK: Stage: the map, or what stands in for it

    @ViewBuilder private func stage(height: CGFloat?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        ZStack(alignment: .top) {
            if journey.hasPlaces, player.mapState != .unavailable { map(height: height) }
            if let overlay = stageOverlay {
                overlay.frame(maxWidth: .infinity, minHeight: height, maxHeight: height == nil ? .infinity : nil)
                    .background(theme.surface, in: shape)
                    .clipShape(shape)
            }
        }
        .frame(minHeight: height)
    }

    /// What covers the map: a group's rows, an unplaced visit, or the map-unavailable panel.
    private var stageOverlay: AnyView? {
        if let frame = player.frame, frame.isGroup { return AnyView(groupRows(frame)) }
        if let step = player.step, !step.isPlaced { return AnyView(unplacedPanel(step)) }
        if !journey.hasPlaces || player.mapState == .unavailable { return AnyView(unavailablePanel) }
        return nil
    }

    private func map(height: CGFloat?) -> some View {
        let lit = player.litPins
        return ReadingMapView(pins: journey.pins.map { BookJourneyMapPins.pin($0, lit: lit.contains($0.id)) },
                              savedCamera: $player.camera, still: true, onEvent: player.mapEvent,
                              move: player.move, arcs: mapArcs, glow: mapGlow) { _ in }
            .overlay(alignment: .bottomTrailing) { if !player.scene.arcs.isEmpty { readingOrderKey } }
            .frame(height: height)
            .clipShape(.rect(cornerRadius: 22))
            // The caption says everything the map shows.
            .accessibilityHidden(true)
            .accessibilityIdentifier("journeyMap")
    }

    /// The arcs so far, the one being drawn on its way in.
    private var mapArcs: [ReadingMapArc] {
        let places = Dictionary(journey.pins.map { ($0.id, CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) },
                                uniquingKeysWith: { first, _ in first })
        let effect = player.effect
        return player.scene.arcs.compactMap { arc in
            guard let from = places[arc.from], let to = places[arc.to] else { return nil }
            let draw = effect.flatMap { effect -> (start: Date, end: Date)? in
                guard effect.arc == arc, let window = effect.beat.travel else { return nil }
                return (effect.date(window.start), effect.date(window.end))
            }
            return ReadingMapArc(id: arc.id, from: from, to: to, strong: arc == player.scene.newest, draw: draw)
        }
    }
    private var mapGlow: ReadingMapGlow? {
        guard let effect = player.effect, let pin = effect.glowPin else { return nil }
        return ReadingMapGlow(id: effect.id, pinID: pin, start: effect.date(effect.beat.glow.start),
                              peak: effect.date(effect.beat.glowPeak), end: effect.date(effect.beat.glow.end))
    }
    /// Says what the arcs are, from the first one on.
    private var readingOrderKey: some View {
        HStack(spacing: 7) {
            Capsule().fill(theme.accent).frame(width: 16, height: 3)
            Text("journey.readingOrder").font(.caption.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .foregroundStyle(theme.foreground)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .padding(10)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .allowsHitTesting(false)
    }

    private func unplacedPanel(_ step: BookJourney.Step) -> some View {
        let listened = step.mode == .listened
        return HStack(spacing: 10) {
            if listened { bars(seed: 0) }
            Image(systemName: listened ? "headphones" : "book.fill")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(theme.accent)
                .frame(width: 92, height: 92)
                .background(theme.canvas, in: Circle())
                .overlay { Circle().strokeBorder(theme.accent.opacity(0.25), lineWidth: 10) }
            if listened { bars(seed: 3) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.accent.opacity(0.08))
        .accessibilityHidden(true)
        .accessibilityIdentifier(listened ? "journeyUnplacedListened" : "journeyUnplacedRead")
    }
    private func bars(seed: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<6, id: \.self) { index in
                Capsule().fill(theme.accent.opacity(0.35)).frame(width: 3, height: [22, 46, 70, 38, 58, 26][(index + seed) % 6])
            }
        }
    }

    private var unavailablePanel: some View {
        VStack(spacing: 10) {
            Image(systemName: "map").font(.title).foregroundStyle(theme.accent).accessibilityHidden(true)
            Text("journey.mapUnavailable").font(.headline)
            Text("journey.placesStillHere").font(.subheadline).foregroundStyle(.secondary)
            if let step = player.step, let title = step.placeTitle {
                HStack(spacing: 12) {
                    Image(systemName: "mappin.and.ellipse").font(.title3).foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title).font(.headline)
                        if let location = step.placeLocation { Text(verbatim: location).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(theme.accent.opacity(0.1), in: .rect(cornerRadius: 16))
                .padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("journeyMapUnavailable")
    }

    private func groupRows(_ frame: BookJourney.Frame) -> some View {
        let rows = journey.rows(of: frame)
        return VStack(spacing: 0) {
            ForEach(rows.shown) { step in
                HStack(spacing: 14) {
                    Image(systemName: step.mode == .listened ? "headphones" : "book.fill")
                        .foregroundStyle(theme.accent)
                        .frame(width: 40, height: 40)
                        .background(theme.accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: step.visitLabel ?? step.placeTitle ?? String(localized: "journey.noPlace")).font(.headline)
                        Text(verbatim: BookJourneyText.day(step.day) + " · " + BookJourneyText.mode(step.mode))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: step.rangeName).font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.vertical, 12)
                if step.id != rows.shown.last?.id || rows.more > 0 { Divider().padding(.leading, 54) }
            }
            if rows.more > 0 {
                Text("journey.more \(rows.more)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).padding(.leading, 54)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxHeight: .infinity, alignment: .center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("journeyGroupRows")
    }

    // MARK: Caption

    private var caption: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label {
                    Text(verbatim: captionLine)
                } icon: {
                    Image(systemName: captionIcon)
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                Spacer(minLength: 8)
                Text("journey.counter \(player.counter.index) \(player.counter.count)").font(.subheadline).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Text(verbatim: captionTitle).font(.system(.largeTitle, design: .serif).weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = captionSubtitle {
                Text(verbatim: subtitle).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: rangeTitle).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let percent = player.step?.percent { Text(verbatim: percent).font(.title3).monospacedDigit() }
            }
            .padding(.top, 10)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: captionSentence))
        .accessibilityIdentifier("journeyCaption")
    }

    private var captionIcon: String {
        if let step = player.step { return step.mode == .listened ? "headphones" : "book.fill" }
        return player.frame?.modes == [.listened] ? "headphones" : "book.fill"
    }
    /// "Nov 12 · Read", "Nov 28 · Read · Last recorded", "Dec 4–5 · Read & listened".
    private var captionLine: String {
        if let step = player.step {
            return ([BookJourneyText.day(step.day), BookJourneyText.mode(step.mode), step.mark.map(BookJourneyText.mark)] as [String?])
                .compactMap { $0 }.joined(separator: " · ")
        }
        guard let frame = player.frame else { return "" }
        return ([BookJourneyText.days(frame.firstDay, frame.lastDay), BookJourneyText.modes(frame.modes), frame.mark.map(BookJourneyText.mark)] as [String?])
            .compactMap { $0 }.joined(separator: " · ")
    }
    private var captionTitle: String {
        if let step = player.step { return step.visitLabel ?? step.placeTitle ?? String(localized: "journey.noPlace") }
        guard let frame = player.frame else { return "" }
        return String(localized: "journey.visits \(frame.steps.lowerBound + 1) \(frame.steps.upperBound + 1) \(journey.steps.count)")
    }
    private var captionSubtitle: String? {
        if let step = player.step {
            if step.visitLabel != nil, let title = step.placeTitle {
                return ([title, step.placeLocation] as [String?]).compactMap { $0 }.joined(separator: " · ")
            }
            return step.placeLocation
        }
        return player.frame.map { _ in String(localized: "journey.pauseToStep") }
    }
    private var rangeTitle: String {
        if let step = player.step { return step.rangeName }
        return journey.isPDF ? String(localized: "journey.pages") : String(localized: "journey.chapters")
    }
    /// What VoiceOver reads: one sentence per visit.
    private var captionSentence: String {
        let sentence: String
        if let step = player.step { sentence = BookJourneyText.sentence(step, of: journey) }
        else if let frame = player.frame { sentence = BookJourneyText.sentence(frame, of: journey) }
        else { return "" }
        // The totals come with the last visit.
        return player.isAtEnd ? BookJourneyText.withTotals(sentence, journey) : sentence
    }

    // MARK: Tiles and progress

    private var tilesRow: some View {
        let tiles = player.tiles
        let active = tiles.first { $0.isActive }?.id
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(tiles) { tile in
                        Group {
                            if let effect = player.effect, effect.turning.contains(tile.id), let before = effect.before[tile.id] {
                                // The page turns inside this visit's tiles only.
                                TimelineView(.animation) { context in
                                    BookJourneyTileView(tile: tile, cell: journey.cells[tile.id], turn: (effect.turn(at: context.date), before))
                                }
                            } else {
                                BookJourneyTileView(tile: tile, cell: journey.cells[tile.id])
                            }
                        }
                        .id(tile.id)
                    }
                }
                .padding(.vertical, 4)
            }
            .onAppear { if let active { proxy.scrollTo(active, anchor: .center) } }
            .onChange(of: active) { _, new in
                guard let new else { return }
                withAnimation(BookJourneyMotion.tileScroll(manual: player.isManual)) { proxy.scrollTo(new, anchor: .center) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(journey.isPDF ? "journey.pages" : "journey.chapters"))
        .accessibilityIdentifier("journeyTiles")
    }

    private var progress: some View {
        let (index, count) = player.counter
        return Group {
            if count <= 24 {
                // The line fills smoothly through the visit on the timer.
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying)) { context in
                    let filled = player.frameFraction(at: context.date)
                    HStack(spacing: 6) {
                        ForEach(0..<count, id: \.self) { segment in
                            Capsule().fill(theme.foreground.opacity(0.12)).frame(height: 4)
                                .overlay(alignment: .leading) {
                                    GeometryReader { geometry in
                                        Capsule().fill(theme.accent)
                                            .frame(width: geometry.size.width * (segment < index - 1 ? 1 : segment == index - 1 ? filled : 0))
                                    }
                                }
                        }
                    }
                }
            } else {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.foreground.opacity(0.12))
                        Capsule().fill(theme.accent).frame(width: geometry.size.width * CGFloat(index) / CGFloat(max(count, 1)))
                    }
                }
                .frame(height: 4)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        if player.isStill {
            doneButton(wide: true)
        } else if player.isManual {
            // Side by side, or stacked when the words would not fit at the accessibility sizes.
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))) {
                Button { player.previous() } label: {
                    Label { Text("journey.previous") } icon: { Image(systemName: "chevron.left") }
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.plain)
                .background(theme.surface, in: Capsule())
                .opacity(player.isAtStart ? 0.4 : 1)
                .disabled(player.isAtStart)
                .accessibilityIdentifier("journeyPrevious")
                if player.isAtEnd {
                    doneButton(wide: true)
                } else {
                    Button { player.next() } label: {
                        Label { Text("journey.next") } icon: { Image(systemName: "chevron.right") }
                            .labelStyle(TrailingIconLabelStyle())
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(theme.onAccent)
                    }
                    .buttonStyle(.plain)
                    .background(theme.accent, in: Capsule())
                    .accessibilityIdentifier("journeyNext")
                }
            }
            .font(.headline)
        } else {
            HStack(spacing: 44) {
                roundButton("backward.end.fill", label: "journey.previous", id: "journeyPrevious") { player.previous() }
                    .disabled(player.isAtStart).opacity(player.isAtStart ? 0.4 : 1)
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : player.reachedEnd ? "arrow.counterclockwise" : "play.fill")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(theme.onAccent)
                        .frame(width: 76, height: 76)
                        .background(theme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(player.isPlaying ? "journey.pause" : player.reachedEnd ? "journey.replay" : "journey.play"))
                .accessibilityIdentifier("journeyPlayPause")
                if player.isAtEnd {
                    roundButton("checkmark", label: "journey.done", id: "journeyDone") { close(true) }
                } else {
                    roundButton("forward.end.fill", label: "journey.next", id: "journeyNext") { player.next() }
                }
            }
            .frame(maxWidth: .infinity)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private func roundButton(_ symbol: String, label: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.semibold))
                .frame(width: 56, height: 56)
                .background(theme.surface, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(id)
    }

    private func doneButton(wide: Bool) -> some View {
        Button { close(true) } label: {
            Label { Text("journey.done") } icon: { Image(systemName: "checkmark") }
                .font(.headline)
                .frame(maxWidth: wide ? .infinity : nil, minHeight: 52)
                .padding(.horizontal, 20)
                .foregroundStyle(theme.onAccent)
        }
        .buttonStyle(.plain)
        .background(theme.accent, in: Capsule())
        .accessibilityIdentifier("journeyDone")
    }

    // MARK: Test probe

    /// What the stage shows, for the probe: the unplaced panel is hidden from VoiceOver, so tests
    /// cannot find it by identifier.
    private var stageName: String {
        if let frame = player.frame, frame.isGroup { return "group" }
        if let step = player.step, !step.isPlaced { return step.mode == .listened ? "unplaced-listened" : "unplaced-read" }
        if !journey.hasPlaces || player.mapState == .unavailable { return "unavailable" }
        return "map"
    }

    @ViewBuilder private var probe: some View {
        #if DEBUG
        if UITesting.flag(.journeyProbe) {
            let camera = player.overview.map { String(format: "%.6f,%.6f,%.6f,%.6f", $0.center.latitude, $0.center.longitude,
                                                     $0.latitudeDelta, $0.longitudeDelta) } ?? "none"
            let position: String = switch player.position {
            case .frame(let index): "frame:\(index)"
            case .step(let index): "step:\(index)"
            }
            let area = player.camera.map { String(format: "%.6f,%.6f,%.6f,%.6f", $0.center.latitude, $0.center.longitude,
                                                   $0.latitudeDelta, $0.longitudeDelta) } ?? "none"
            let titles = Dictionary(journey.pins.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            let name = { (id: String) in titles[id] ?? id }
            let view: String = switch player.shownView {
            case .overview: "overview"
            case .glide(let from, let to): "glide:\(name(from))>\(name(to))"
            }
            let arcs = player.scene.arcs.map { name($0.from) + ">" + name($0.to) }.joined(separator: "|")
            let effect = player.effect
            let motion = "view=\(view);glides=\(player.glides);arcs=\(arcs);newest=\(player.scene.newest.map { name($0.from) + ">" + name($0.to) } ?? "");"
                + "effect=\(effect == nil ? 0 : 1);glow=\(effect?.glowPin.map(name) ?? "");turn=\((effect?.turning.sorted() ?? []).map(String.init).joined(separator: "|"));"
                + "drawing=\(effect?.arc.map { name($0.from) + ">" + name($0.to) } ?? "");key=\(player.scene.arcs.isEmpty ? 0 : 1);"
                + "totals=\(player.isAtEnd ? BookJourneyText.totals(journey) : "");area=\(area)"
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("journeyProbe")
                .accessibilityValue("position=\(position);playing=\(player.isPlaying ? 1 : 0);manual=\(player.isManual ? 1 : 0);"
                                    + "end=\(player.reachedEnd ? 1 : 0);map=\(player.mapState);maps=\(player.mapsMade);camera=\(camera);"
                                    + "frames=\(journey.frames.count);steps=\(journey.steps.count);pins=\(journey.pins.map(\.title).joined(separator: "|"));pinIDs=\(journey.pins.map(\.id).joined(separator: "|"));"
                                    + "lit=\(player.litPins.sorted().joined(separator: "|"));stage=\(stageName);" + motion)
                .accessibilityIdentifier("journeyProbe")
        }
        #endif
    }
}

/// Words, then the icon: "Next ›".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.title; configuration.icon }
    }
}

/// One cell of the row during playback. Only cells touched so far are filled; a faint outline
/// marks one a later visit will touch, and grey is No record. The active cells are outlined.
struct BookJourneyTileView: View {
    @Environment(\.leafTheme) private var theme
    let tile: BookJourney.Tile
    let cell: TimelineCell
    /// The page turning across it, from how it looked before this visit (`BookJourneyMotion`).
    var turn: (progress: Double, before: BookJourney.Tile)? = nil
    private let size = TimelineCellView.tile, ring = TimelineCellView.ring
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let turn, turn.progress < 1 {
                    BookJourneyPageTurn(progress: turn.progress, before: turn.before, after: tile)
                } else {
                    BookJourneyTileFace(tile: tile)
                }
                if let badge = tile.badge {
                    Text(verbatim: badge).font(.caption2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .foregroundStyle(tile.state == .mapped ? theme.onAccent : theme.foreground)
                }
            }
            .frame(width: size, height: size)
            .padding(ring)
            .overlay {
                if tile.isActive { RoundedRectangle(cornerRadius: 9).strokeBorder(theme.foreground, lineWidth: 3) }
            }
            Text(verbatim: cell.caption).font(.caption.weight(tile.isActive ? .bold : .regular)).lineLimit(1).minimumScaleFactor(0.6)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 3)
                .frame(maxWidth: size + 2 * ring)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: BookJourneyText.tile(tile, cell: cell)))
        .accessibilityAddTraits(tile.isActive ? .isSelected : [])
        .accessibilityIdentifier("journeyTile-\(cell.number)")
    }
}

/// A tile's fill: the page's swatch, or the faint outline of one a later visit will touch.
struct BookJourneyTileFace: View {
    @Environment(\.leafTheme) private var theme
    let tile: BookJourney.Tile
    var body: some View {
        if tile.isUpcoming {
            RoundedRectangle(cornerRadius: 6).fill(theme.canvas)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.foreground.opacity(0.22), lineWidth: 1.5) }
        } else {
            TimelineSwatch(state: tile.state)
        }
    }
}

/// The player's words. Leaf's own words go through Localizable.strings (English and
/// Simplified Chinese); days follow the phone's first language, as the map's do; titles,
/// chapter names and place names stay as recorded.
enum BookJourneyText {
    private static var locale: Locale { OfflineMapLanguage.preferred.locale }
    private static func date(_ day: LocalDay) -> Date { day.date() ?? Date(timeIntervalSince1970: 0) }

    /// "Nov 12", 11月12日.
    static func day(_ day: LocalDay) -> String { date(day).formatted(.dateTime.month(.abbreviated).day().locale(locale)) }
    /// "November 15", for VoiceOver.
    static func longDay(_ day: LocalDay) -> String { date(day).formatted(.dateTime.month(.wide).day().locale(locale)) }
    /// "Dec 4–5", or one day.
    static func days(_ first: LocalDay, _ last: LocalDay) -> String {
        guard first < last else { return day(first) }
        return (date(first)..<date(last)).formatted(.interval.month(.abbreviated).day().locale(locale))
    }
    /// The whole run: "Nov 10–28, 2026", 2026年11月10日至28日.
    static func dayRange(_ journey: BookJourney) -> String {
        guard let first = journey.steps.first?.day, let last = journey.steps.last?.day else { return "" }
        guard first < last else { return date(first).formatted(.dateTime.year().month(.abbreviated).day().locale(locale)) }
        return (date(first)..<date(last)).formatted(.interval.year().month(.abbreviated).day().locale(locale))
    }
    static func mode(_ mode: BookPlaces.Mode) -> String {
        mode == .read ? String(localized: "journey.read") : String(localized: "journey.listened")
    }
    static func modes(_ modes: Set<BookPlaces.Mode>) -> String {
        modes.count > 1 ? String(localized: "journey.readAndListened") : modes.first.map(mode) ?? ""
    }
    static func mark(_ mark: BookJourney.EndMark) -> String {
        mark == .finishedHere ? String(localized: "journey.finishedHere") : String(localized: "journey.lastRecorded")
    }

    /// "Visit 3 of 5. November 15. Listened. No place recorded. Chapter 4, 36 to 44 percent."
    static func sentence(_ step: BookJourney.Step, of journey: BookJourney) -> String {
        var place: [String] = []
        if let label = step.visitLabel { place.append(label) }
        if let title = step.placeTitle {
            place.append(([title, step.placeLocation?.replacingOccurrences(of: " · ", with: String(localized: "journey.listSeparator"))] as [String?])
                .compactMap { $0 }.joined(separator: String(localized: "journey.listSeparator")))
        } else {
            place.append(String(localized: "journey.noPlace"))
        }
        var parts = [String(localized: "journey.visitOf \(step.index + 1) \(journey.steps.count)"), longDay(step.day), mode(step.mode)]
        parts += place
        parts.append(spokenRange(step, of: journey))
        if let mark = step.mark { parts.append(Self.mark(mark)) }
        return sentence(parts)
    }

    /// "Visits 2 to 34 of 100. January 1 to February 3. Read and listened."
    static func sentence(_ frame: BookJourney.Frame, of journey: BookJourney) -> String {
        let days = frame.firstDay < frame.lastDay
            ? String(localized: "journey.spokenRange \(longDay(frame.firstDay)) \(longDay(frame.lastDay))") : longDay(frame.firstDay)
        var parts = [String(localized: "journey.spokenVisits \(frame.steps.lowerBound + 1) \(frame.steps.upperBound + 1) \(journey.steps.count)"),
                     days, frame.modes.count > 1 ? String(localized: "journey.spokenReadAndListened") : modes(frame.modes)]
        if let mark = frame.mark { parts.append(Self.mark(mark)) }
        return sentence(parts)
    }

    /// "5 days · 5 visits · 2 places": distinct local days, visits and pins, with no place count
    /// when no visit has a pin.
    static func totals(_ journey: BookJourney) -> String {
        totalsParts(journey).joined(separator: " · ")
    }
    private static func totalsParts(_ journey: BookJourney) -> [String] {
        let days = Set(journey.steps.map(\.day)).count, visits = journey.steps.count, places = journey.pins.count
        var parts = [days == 1 ? String(localized: "journey.totals.oneDay") : String(localized: "journey.totals.days \(days)"),
                     visits == 1 ? String(localized: "journey.totals.oneVisit") : String(localized: "journey.totals.visits \(visits)")]
        if places > 0 {
            parts.append(places == 1 ? String(localized: "journey.totals.onePlace") : String(localized: "journey.totals.places \(places)"))
        }
        return parts
    }
    /// The last visit's sentence, then the totals: "… Last recorded. 5 days, 5 visits, 2 places."
    static func withTotals(_ sentence: String, _ journey: BookJourney) -> String {
        let totals = Self.sentence([totalsParts(journey).joined(separator: String(localized: "journey.listSeparator"))])
        let stop = String(localized: "journey.sentenceStop")
        return sentence + (stop.hasSuffix("。") ? "" : " ") + totals
    }

    private static func sentence(_ parts: [String]) -> String {
        let stop = String(localized: "journey.sentenceStop")
        return parts.filter { !$0.isEmpty }.map { $0 + stop }.joined(separator: stop.hasSuffix("。") ? "" : " ")
    }

    /// "Chapter 4, 36 to 44 percent", "about 31 to 35 percent", "Pages 48 to 51".
    static func spokenRange(_ step: BookJourney.Step, of journey: BookJourney) -> String {
        if journey.isPDF {
            let first = step.units.lowerBound + 1, last = step.units.upperBound + 1
            return first == last ? String(localized: "journey.spokenPage \(first)") : String(localized: "journey.spokenPages \(first) \(last)")
        }
        guard let percent = step.percent else { return step.rangeName }
        let numbers = percent.split { !$0.isNumber }.map(String.init)
        let about = percent.rangeOfCharacter(from: .decimalDigits).map { percent[..<$0.lowerBound] }?
            .trimmingCharacters(in: .whitespaces).isEmpty == false
        let spoken: String
        switch numbers.count {
        case 0: spoken = percent
        case 1: spoken = about ? String(localized: "journey.spokenAboutPercent \(numbers[0])") : String(localized: "journey.spokenPercent \(numbers[0])")
        default: spoken = about ? String(localized: "journey.spokenAboutPercents \(numbers[0]) \(numbers[1])")
                                : String(localized: "journey.spokenPercents \(numbers[0]) \(numbers[1])")
        }
        return step.rangeName + String(localized: "journey.listSeparator") + spoken
    }

    /// A tile for VoiceOver: "Chapter 4, 2 visits, read or listened, no place recorded".
    static func tile(_ tile: BookJourney.Tile, cell: TimelineCell) -> String {
        var parts = [cell.title]
        if tile.visitsSoFar == 1 { parts.append(String(localized: "journey.tileOneVisit")) }
        if tile.visitsSoFar > 1 { parts.append(String(localized: "journey.tileVisits \(tile.visitsSoFar)")) }
        if tile.visitsSoFar == 0 {
            parts.append(tile.isUpcoming ? String(localized: "journey.tileLater") : String(localized: "journey.tileNoRecord"))
        } else {
            parts.append(tile.state == .mapped ? String(localized: "journey.tileMapped") : String(localized: "journey.tileNoPlace"))
        }
        return parts.joined(separator: String(localized: "journey.listSeparator"))
    }
}
