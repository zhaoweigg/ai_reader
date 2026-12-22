import CoreLocation
import SwiftUI

/// Where I read: one book's places on a map, a timeline of its chapters (pages for a PDF)
/// and its visits. Tapping a chapter lights the places it was read in; tapping a place lights
/// every part read there. Nothing here changes the book: only Read from here opens it.
struct WhereIReadView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @Environment(\.leafTheme) private var theme
    /// The book file's fingerprint: places belong to one edition.
    let edition: String
    /// A place to start on, when opened from that place in Reading places: an area id, or
    /// any area of a city.
    var focus: String? = nil

    var body: some View {
        if let places = BookPlaces.load(edition: edition, journal: journal, library: library) {
            WhereIReadContent(edition: edition, bookID: library.books.first { $0.fingerprint == edition }?.id,
                              places: places, focus: focus)
        } else {
            ContentUnavailableView("No places recorded for this book", systemImage: "map",
                                   description: Text("Places appear here after you read or listen with Remember where I read on."))
                .background(theme.canvas.ignoresSafeArea())
                .navigationTitle("Where I read").navigationBarTitleDisplayMode(.inline)
                .accessibilityIdentifier("whereIReadEmpty")
        }
    }
}

private struct WhereIReadContent: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.readFromHere) private var readFromHere
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var capture: ReadingPlaceCapture
    /// The book in the library, when it still is: Read from here and Preview need it.
    let edition: String
    let bookID: UUID?
    let places: BookPlaces
    @State private var selection: PlacesSelection
    @State private var placesListOpen = false
    @State private var detail: BookPlaces.Visit?
    @State private var mapCamera: ReadingMapCamera?
    @State private var asksToDeleteHistory = false
    @State private var historyDeleteFailed = false
    @State private var shareJourney = false
    /// Book journey playing over the page; the page itself is left as it was.
    @State private var journeyPlayer: JourneyPlayback?
    @State private var hasPlayedJourney = false
    /// After a journey played to Done, the map shows every place again from a fresh fit.
    @State private var mapAfterJourney: UUID?
    /// Fixed at opening: a focused place starts the map on it, otherwise it fits every pin.
    private let initialViewport: ReadingMapViewport

    /// `focus`: a place to start on, when opened from that place in Reading places.
    init(edition: String, bookID: UUID?, places: BookPlaces, focus: String?) {
        self.edition = edition
        self.bookID = bookID; self.places = places
        // Reading places may name an area or a city pin.
        let start = focus.flatMap { focus in places.places.first { $0.id == focus || $0.areaIDs.contains(focus) }?.id }
        _selection = State(initialValue: start.map { .place($0) } ?? .none)
        initialViewport = start.map { .place($0) } ?? .pins
    }

    private var book: Book? { bookID.flatMap(library.book) }
    private var cells: [TimelineCell] { places.timeline }
    private var isPDF: Bool { if case .pages = places.units { return true } else { return false } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    journeyActions
                    map
                    placesList
                    timeline(proxy)
                    visitList
                }
                .padding(.horizontal, 20).padding(.bottom, 32)
            }
        }
        .background(theme.canvas.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Delete this book’s reading places", role: .destructive) { asksToDeleteHistory = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Book reading places actions")
                .accessibilityIdentifier("bookReadingPlacesActions")
            }
        }
        .confirmationDialog("Delete this book’s reading places?", isPresented: $asksToDeleteHistory, titleVisibility: .visible) {
            Button("Delete reading places", role: .destructive) {
                capture.finishBeforeHistoryChange()
                historyDeleteFailed = !journal.deleteHistory(edition: edition)
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The book and its highlights stay in Leaf.") }
        .alert("Could not delete reading places", isPresented: $historyDeleteFailed) { Button("OK", role: .cancel) {} }
        .readingPlacesPrivacyShield()
        .navigationTitle("Where I read")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $journeyPlayer) { playback in
            BookJourneyScreen(player: playback.player) { finished in endJourney(finished: finished) }
                .environmentObject(library)
                .environmentObject(journal)
                .environment(\.leafTheme, theme)
        }
        .sheet(item: $detail) { visit in
            BookPlaceVisitEditor(edition: edition, bookID: bookID, visitID: visit.id)
                .presentationDetents([.medium, .large])
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
        .fullScreenCover(isPresented: $shareJourney) {
            BookJourneySharePreview(edition: edition)
                .environment(\.leafTheme, theme)
        }
        .onChange(of: selection) { _, new in
            AccessibilityNotification.Announcement(places.announcement(for: new, cells: cells)).post()
        }
        .accessibilityIdentifier("whereIRead")
    }

    // MARK: Header

    private var header: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            if let book { BookCover(book: book, coverURL: library.coverURL(book)).frame(width: 52).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 4) {
                Text(book?.title ?? places.title).font(.system(.title2, design: .serif)).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                Text(([places.countsLabel, book.map { ReadingStatus($0).label }] as [String?]).compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("whereIReadHeader")
    }

    // MARK: Book journey

    /// Play journey and Share card, for the whole visible book.
    @ViewBuilder private var journeyActions: some View {
        if let journey = BookJourney.load(edition: edition, journal: journal, library: library) {
            BookJourneyActions(hasFilter: selection != .none, hasPlayed: hasPlayedJourney, play: {
                let manual = BookJourneyScreen.wantsManual(reduceMotion: reduceMotion, voiceOver: voiceOver, typeSize: typeSize)
                journeyPlayer = JourneyPlayback(player: BookJourneyPlayer(journey: journey, manual: manual))
            }, share: { shareJourney = true })
        }
    }

    /// × leaves the page as it was; Done shows every place again, as after the last visit.
    private func endJourney(finished: Bool) {
        journeyPlayer = nil
        hasPlayedJourney = true
        guard finished else { return }
        selection = .none
        mapCamera = nil
        mapAfterJourney = UUID()
    }

    private struct JourneyPlayback: Identifiable {
        let id = UUID()
        let player: BookJourneyPlayer
    }

    // MARK: Map and places list

    private var map: some View {
        let emphasized = places.emphasizedPlaces(for: selection, cells: cells)
        return ReadingMapView(pins: places.places.map { place in
            ReadingMapPin(id: place.id, coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                          radius: place.radius, title: place.title, subtitle: [location(place), subtitle(place)].compactMap { $0 }.joined(separator: " · "),
                          emphasis: emphasized.contains(place.id), titleIsMapName: !place.isPersonalName)
        }, selectedID: selectedPlace, initialViewport: mapAfterJourney == nil ? initialViewport : .pins, savedCamera: $mapCamera) { id in
            select(.place(id))
        }
        .id(mapAfterJourney)
        .frame(height: verticalSizeClass == .compact ? 240 : 300)
        .clipShape(.rect(cornerRadius: 22))
        .accessibilityIdentifier("whereIReadMap")
    }
    private var selectedPlace: String? { if case .place(let id) = selection { return id } else { return nil } }

    /// Where a place is, under its title: "Washington, United States", or under a personal
    /// name "Portland, Oregon, United States" (in Chinese 美国俄勒冈州波特兰).
    private func location(_ place: BookPlaces.Place) -> String? { VisitText.location(place) }

    /// "Prologue, Ch. 1 · 2 visits" (the tiles' captions) or "pp. 48–51, pp. 60–72 · 2 visits".
    private func subtitle(_ place: BookPlaces.Place) -> String {
        let visits = places.visits(at: place.id)
        // A PDF names the pages read there, not the timeline's bands.
        let parts = isPDF
            ? visits.map(\.range).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
            : cells.filter { $0.placeIDs.contains(place.id) }.map(\.caption).joined(separator: ", ")
        return "\(parts) · \(BookPlaces.count(visits.count, "visit"))"
    }

    private var placesList: some View {
        DisclosureGroup(isExpanded: $placesListOpen) {
            VStack(spacing: 0) {
                ForEach(places.places) { place in
                    Button { select(.place(place.id)) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(place.title).font(.body.weight(.semibold))
                                if let line = location(place) {
                                    Text(line).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("placeWhere")
                                }
                                Text(subtitle(place)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if selectedPlace == place.id { Image(systemName: "checkmark").foregroundStyle(theme.accent) }
                        }
                        .padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedPlace == place.id ? .isSelected : [])
                    .accessibilityIdentifier("placeRow-\(place.title)")
                    if place.id != places.places.last?.id { Divider() }
                }
            }
        } label: {
            Text(BookPlaces.count(places.places.count, "place")).font(.headline)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(theme.surface, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whereIReadPlacesList")
    }

    // MARK: Timeline

    private func timeline(_ proxy: ScrollViewProxy) -> some View {
        let ringed = places.ringedCells(for: selection, cells: cells)
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { timelineTitle; Spacer(minLength: 8); selectionStatus }
                VStack(alignment: .leading, spacing: 6) { timelineTitle; selectionStatus }
            }
            ScrollViewReader { row in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(cells) { cell in
                            // "You are here" is wider than its tile: at either end of the row it reaches inwards.
                            let edge: Alignment = switch TimelineCell.hereEdge(of: cell.id, in: cells) {
                            case .leading: .leading
                            case .trailing: .trailing
                            case .centre: .center
                            }
                            TimelineCellView(cell: cell, selected: selection == .cell(cell.id), ringed: ringed.contains(cell.id),
                                             selection: selection, hereAlignment: edge) {
                                select(.cell(cell.id))
                            }
                            .id(cell.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(isPDF ? "Pages" : "Chapters")
                .accessibilityIdentifier("whereIReadTimeline")
                .onAppear { scrollTimeline(row, animated: false) }
                .onChange(of: selection) { _, _ in scrollTimeline(row, animated: true) }
            }
            legend
        }
    }
    private var timelineTitle: some View { Text(isPDF ? "Pages" : "Chapters").font(.title3.weight(.semibold)) }
    @ViewBuilder private var selectionStatus: some View {
        switch selection {
        case .none: EmptyView()
        case .cell(let index):
            HStack(spacing: 10) {
                Text("\(cells.first { $0.id == index }?.title ?? "") selected").foregroundStyle(theme.accent)
                showAll
            }.font(.subheadline)
        case .place(let id):
            HStack(spacing: 10) {
                Text("\(places.place(id)?.title ?? "") selected").foregroundStyle(theme.accent)
                showAll
            }.font(.subheadline)
        }
    }
    private var showAll: some View {
        Button("Show all") { select(.none) }.font(.subheadline.weight(.semibold)).accessibilityIdentifier("whereIReadShowAll")
    }
    private func scrollTimeline(_ row: ScrollViewProxy, animated: Bool) {
        let target: Int? = switch selection {
        case .cell(let index): index
        case .place: places.ringedCells(for: selection, cells: cells).min()
        case .none: cells.first { $0.isCurrent }?.id
        }
        guard let target else { return }
        if animated { withAnimation { row.scrollTo(target, anchor: .center) } } else { row.scrollTo(target, anchor: .center) }
    }

    private var legend: some View {
        let items: [(TimelineCell.State, String)] = [(.mapped, "Mapped"), (.noPlace, "Read or listened · no place"), (.noRecord, "No record")]
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { ForEach(items, id: \.1) { legendItem($0.0, $0.1) } }
            VStack(alignment: .leading, spacing: 6) { ForEach(items, id: \.1) { legendItem($0.0, $0.1) } }
        }
        .font(.caption).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
    private func legendItem(_ state: TimelineCell.State, _ text: String) -> some View {
        HStack(spacing: 6) { TimelineSwatch(state: state).frame(width: 14, height: 14); Text(text) }
    }

    // MARK: Visits

    private var visitList: some View {
        let visits = places.visits(for: selection, cells: cells)
        return VStack(spacing: 0) {
            ForEach(visits) { visit in
                Button { detail = visit } label: { VisitRow(places: places, visit: visit) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the visit")
                    .accessibilityIdentifier("visitRow-\(visit.id)")
                if visit.id != visits.last?.id { Divider().padding(.leading, 18) }
            }
        }
        .background(theme.surface, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whereIReadVisits")
    }

    private func select(_ new: PlacesSelection) {
        withAnimation(.snappy) { selection = selection == new ? .none : new }
    }
}

// MARK: - Pieces

/// One visit as a row: "Café by the river · Kyoto" over "12 Nov · Ch. 4, 31–35% · Read · 2 highlights".
struct VisitRow: View {
    @Environment(\.leafTheme) private var theme
    let places: BookPlaces
    let visit: BookPlaces.Visit
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                // Never squeezed to one line: "Near Alice Springs · Northern Territ…" over an empty line.
                VisitText.titleText(visit, in: places).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Text(VisitText.details(visit, in: places)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.accent).accessibilityHidden(true)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The words for a visit, shared by rows, the detail and VoiceOver.
enum VisitText {
    /// "Café by the river · Kyoto", "Home · Portland"; a named visit uses its own name: "Train to Osaka".
    static func title(_ visit: BookPlaces.Visit, in places: BookPlaces) -> String {
        guard let place = places.place(visit.placeID) else { return visit.label ?? (mode(visit) + " · " + String(localized: "no place recorded")) }
        let name = visit.label ?? visit.areaTitle ?? place.title
        return [name, broader(visit, place, name: name)].compactMap { $0 }.joined(separator: " · ")
    }
    /// The wider name after a visit's own: its city pin's title, else the area's label.
    static func broader(_ visit: BookPlaces.Visit, _ place: BookPlaces.Place, name: String) -> String? {
        if place.title != name { return place.title }
        return place.areaLabel
    }
    /// Where the visit's place is, after the title: "Washington, United States".
    static func location(_ visit: BookPlaces.Visit, in places: BookPlaces) -> String? {
        places.place(visit.placeID).flatMap { $0.wider }
    }
    /// The row's first line: the title, then where it is in a quieter style, wrapping to a
    /// second line when long: "Bothell · Washington, United States".
    static func titleText(_ visit: BookPlaces.Visit, in places: BookPlaces) -> Text {
        let title = Text(title(visit, in: places)).font(.body.weight(.semibold))
        guard let wider = location(visit, in: places) else { return title }
        return title + Text(" · " + wider).font(.subheadline).foregroundColor(.secondary)
    }
    /// Under a place's title: where it is, after the area's own label when the title is a
    /// personal name: "Portland, Oregon, United States".
    static func location(_ place: BookPlaces.Place) -> String? {
        guard let wider = place.wider else { return place.areaLabel }
        guard let label = place.areaLabel else { return wider }
        return AreaLabel.isChinese(wider) && AreaLabel.isChinese(label) ? wider + label : "\(label), \(wider)"
    }
    static func details(_ visit: BookPlaces.Visit, in places: BookPlaces) -> String {
        var parts = [day(visit.day), visit.range, mode(visit)]
        if places.place(visit.placeID) == nil { parts.append(String(localized: "no place")) }
        if !visit.highlightIDs.isEmpty { parts.append(BookPlaces.count(visit.highlightIDs.count, "highlight")) }
        if visit.finishedHere { parts.append(String(localized: "Finished here")) }
        return parts.joined(separator: " · ")
    }
    static func mode(_ visit: BookPlaces.Visit) -> String { visit.mode == .read ? String(localized: "Read") : String(localized: "Listened") }
    /// "12 Nov" in English, "11月12日" in Chinese: the locale decides.
    /// The system's first language, as the map uses: the app itself has no Chinese strings, so
    /// `Locale.current` would stay English on a Chinese phone.
    private static var locale: Locale { OfflineMapLanguage.preferred.locale }
    static func day(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).locale(locale)) }
    static func longDay(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(locale)) }
}

/// A chapter, page or band in the timeline. Its state shows as fill, pattern, a number
/// and words, so colour is never the only cue.
struct TimelineCellView: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let cell: TimelineCell
    let selected: Bool
    let ringed: Bool
    /// What is selected on the page: with a place, the tile counts the visits there.
    var selection: PlacesSelection = .none
    /// Where the tile and "you are here" line up in the cell when the words are wider than
    /// the tile: at either end of the row they reach inwards.
    var hereAlignment: Alignment = .center
    let action: () -> Void
    /// The tile's side, and the room its outline takes around it.
    static let tile: CGFloat = 44, ring: CGFloat = 3
    var body: some View {
        Button(action: action) {
            // Everything is drawn inside the cell, so the row's edges never clip the outline
            // and the words never reach into the next cell.
            VStack(alignment: hereAlignment.horizontal, spacing: 6) {
                VStack(spacing: 6) {
                    ZStack {
                        TimelineSwatch(state: cell.state)
                        if let badge = cell.visitBadge(for: selection) {
                            // How many visits, marked as a count: "3×".
                            // Inside a fixed tile: capped so "12×" fits rather than turning into "…".
                            Text(badge).font(.caption2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                                .foregroundStyle(cell.state == .mapped ? theme.onAccent : theme.foreground)
                        }
                    }
                    .frame(width: Self.tile, height: Self.tile)
                    .padding(Self.ring)
                    .overlay {
                        if selected || ringed {
                            RoundedRectangle(cornerRadius: 9).strokeBorder(theme.foreground, lineWidth: selected ? 3 : 2)
                        }
                    }
                    // The chapter or page, named as one: "Ch. 4", "p. 12".
                    // Capped so the captions of neighbouring cells never run together ("Ch. 3Ch. 4").
                    Text(cell.caption).font(.caption.weight(selected ? .bold : .regular)).lineLimit(1).minimumScaleFactor(0.6)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: Self.tile + 2 * Self.ring)
                }
                if cell.isCurrent {
                    // At the largest sizes the words would not fit under one cell; VoiceOver still says them.
                    Text(typeSize.isAccessibilitySize ? "▲" : "▲ you are here").font(.caption2).foregroundStyle(theme.accent)
                        .lineLimit(1).fixedSize()
                        .accessibilityIdentifier("timelineYouAreHere")
                } else if !typeSize.isAccessibilitySize {
                    Text(" ").font(.caption2).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("timelineCell-\(cell.number)")
    }
    private var label: String {
        let label = cell.accessibilityLabel(for: selection)
        return ringed ? label + ", " + String(localized: "read at the selected place") : label
    }
}

/// Mapped is filled, no place is hatched, no record is pale.
struct TimelineSwatch: View {
    @Environment(\.leafTheme) private var theme
    let state: TimelineCell.State
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        switch state {
        case .mapped: shape.fill(theme.accent)
        case .noRecord: shape.fill(theme.foreground.opacity(0.08))
        case .noPlace:
            shape.fill(theme.accent.opacity(0.18))
                .overlay {
                    Canvas { context, size in
                        var path = Path()
                        var x = -size.height
                        while x < size.width { path.move(to: CGPoint(x: x, y: size.height)); path.addLine(to: CGPoint(x: x + size.height, y: 0)); x += 7 }
                        context.stroke(path, with: .color(theme.accent.opacity(0.55)), lineWidth: 2.5)
                    }
                    .clipShape(shape)
                }
        }
    }
}
