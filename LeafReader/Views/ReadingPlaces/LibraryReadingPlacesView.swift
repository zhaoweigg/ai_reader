import Combine
import CoreLocation
import SwiftUI

/// A separate Library destination keeps the journal off the ordinary bookshelf.
struct LibraryReadingPlacesView: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.readFromHere) private var readFromHere
    @Environment(\.readingPlacesPrivacy) private var privacy
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @State private var query = ""
    @State private var year: Int?
    @State private var mode: Mode = .map
    @State private var selection: Selection?
    @State private var lastSelectedID: String?
    @State private var mapCamera: ReadingMapCamera?
    @State private var pendingRead: (book: UUID, locator: String)?
    @FocusState private var searchFocused: Bool
    @AccessibilityFocusState private var focusedPlace: String?

    private enum Mode: String, CaseIterable { case map = "Map", list = "Places list" }
    private struct Selection: Identifiable { let id: String }

    var body: some View {
        let index = ReadingPlacesIndex(journal: journal, year: year, query: query, locale: OfflineMapLanguage.preferred.locale)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                search
                Picker("Presentation", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("readingPlacesPresentation")
                if !index.years.isEmpty { yearPicker(index.years) }

                if !journal.isAvailable {
                    ContentUnavailableView("Reading places unavailable", systemImage: "lock",
                                           description: Text("Open this screen again after unlocking this device."))
                } else if index.areas.isEmpty {
                    empty(index.years.isEmpty)
                } else if mode == .map {
                    map(index)
                    Text("\(ReadingPlacesText.count(index.groups.count, "place")) · \(ReadingPlacesText.count(index.bookCount, "book"))")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(theme.surface, in: .rect(cornerRadius: 15))
                        .accessibilityIdentifier("readingPlacesSummary")
                } else {
                    VStack(spacing: 12) {
                        ForEach(index.groups) { place in
                            VStack(spacing: 0) {
                                placeRow(place)
                                ForEach(place.children.filter { $0.title != place.title }) { child in
                                    Divider().padding(.leading, 32)
                                    placeRow(child, child: true)
                                }
                            }
                            .background(theme.surface, in: .rect(cornerRadius: 15))
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(theme.canvas.ignoresSafeArea())
        .navigationTitle("Reading places")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ReadingPlacesSettingsView()
                } label: {
                    Label("Reading places settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("openReadingPlacesSettings")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { searchFocused = false }
                    .accessibilityIdentifier("readingPlacesSearchDone")
            }
        }
        .readingPlacesPrivacyShield()
        .onReceive(privacy?.$state.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { state in
            if state.visibility != .visible { searchFocused = false }
        }
        .onChange(of: index.years) { _, years in
            if let year, !years.contains(year) { self.year = nil }
        }
        .sheet(item: $selection, onDismiss: placeDismissed) { selected in
            ReadingPlaceBooksSheet(placeID: selected.id, year: year, query: query)
                .environment(\.leafTheme, theme).tint(theme.accent)
                .environment(\.readFromHere) { id, locator in
                    pendingRead = (id, locator)
                    selection = nil
                }
        }
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search places", text: $query, axis: .vertical).focused($searchFocused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .lineLimit(1...3).fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
                .accessibilityIdentifier("readingPlacesSearch")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13).frame(minHeight: 46)
        .background(theme.surface, in: .rect(cornerRadius: 12))
    }

    private func yearPicker(_ years: [Int]) -> some View {
        Picker("Year", selection: $year) {
            Text("All time").tag(Optional<Int>.none)
            ForEach(years, id: \.self) { value in Text(verbatim: String(value)).tag(Optional(value)) }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("readingPlacesYear")
    }

    private func map(_ index: ReadingPlacesIndex) -> some View {
        let areaPins = index.areas.compactMap(pin)
        let cityPins = index.groups.compactMap(pin)
        return ReadingMapView(pins: areaPins, selectedID: lastSelectedID,
                              pinsAtScale: { $0 >= 50 ? cityPins : areaPins },
                              savedCamera: $mapCamera, onSelect: show)
            .frame(height: verticalSizeClass == .compact ? 240 : 336)
    }

    private func pin(_ place: ReadingPlacesIndex.Place) -> ReadingMapPin? {
        guard let area = place.areas.first else { return nil }
        let center = CLLocationCoordinate2D(latitude: area.latitude, longitude: area.longitude)
        let radius = place.areas.dropFirst().reduce(area.radius) { radius, child in
            let childCenter = CLLocationCoordinate2D(latitude: child.latitude, longitude: child.longitude)
            return max(radius, OfflinePlaceNamer.distance(center, childCenter) + child.radius)
        }
        let count = ReadingPlacesText.count(place.books.count, "book")
        let detail = [place.wider, count].compactMap { $0 }.joined(separator: " · ")
        return ReadingMapPin(id: place.id, coordinate: center, radius: radius, title: place.title,
                             subtitle: detail, accessibilityValue: count,
                             titleIsMapName: !place.areas.contains { $0.hasPersonalName && $0.title == place.title })
    }

    private func placeRow(_ place: ReadingPlacesIndex.Place, child: Bool = false) -> some View {
        let count = ReadingPlacesText.count(place.books.count, "book")
        return Button { show(place.id) } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: place.title).font(child ? .body : .headline)
                    // A town's areas are in its region; only the town says where it is.
                    Text(verbatim: [child ? nil : place.wider, count].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.accent).accessibilityHidden(true)
            }
            .padding(.leading, child ? 32 : 16).padding(.trailing, 16).padding(.vertical, 11)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: [place.title, child ? nil : place.wider].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(Text(verbatim: count))
        .accessibilityIdentifier("readingPlacesRow-\(place.id)")
        .accessibilityFocused($focusedPlace, equals: place.id)
    }

    @ViewBuilder private func empty(_ journalIsEmpty: Bool) -> some View {
        if journalIsEmpty {
            ContentUnavailableView("No reading places yet", systemImage: "map",
                                   description: Text("Places appear here after Leaf records reading or listening on this device."))
        } else {
            ContentUnavailableView {
                Label("No matching places", systemImage: "magnifyingglass")
            } description: {
                Text("Try a different place name or year.")
            } actions: {
                Button("Clear filters") { query = ""; year = nil }
            }
        }
    }

    private func show(_ id: String) {
        searchFocused = false
        lastSelectedID = id
        selection = Selection(id: id)
    }

    private func placeDismissed() {
        if let target = pendingRead {
            pendingRead = nil
            readFromHere(target.book, target.locator)
        } else {
            focusedPlace = lastSelectedID
        }
    }
}

private enum ReadingPlacesText {
    static func count(_ number: Int, _ noun: String) -> String {
        "\(number.formatted()) \(noun)\(number == 1 ? "" : "s")"
    }

    static func day(_ day: LocalDay) -> String {
        day.date()?.formatted(.dateTime.month(.abbreviated).day().year().locale(dateLocale)) ?? ""
    }

    static func dates(_ visits: [PlaceVisit]) -> String {
        let days = visits.map(\.day)
        guard let first = days.min(), let last = days.max() else { return "" }
        if first == last { return day(first) }
        guard let from = first.date(), let to = last.date() else { return "" }
        let formatter = DateIntervalFormatter()
        formatter.locale = dateLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: from, to: to)
    }

    private static var dateLocale: Locale {
        // The supported app language can fall back to English. Keep the reader's
        // preferred language for dates, along with the device region and calendar.
        let language = OfflineMapLanguage.preferred.locale.language
        var components = Locale.Components(locale: .current)
        components.languageComponents.languageCode = language.languageCode
        components.languageComponents.script = language.script
        return Locale(components: components)
    }
}

private struct ReadingPlaceBooksSheet: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var capture: ReadingPlaceCapture
    let placeID: String
    let year: Int?
    let query: String
    @State private var childID: String?
    @State private var path: [String] = []
    @State private var lastBookID: String?
    @State private var rename: ReadingArea?
    @State private var deleting: ReadingArea?
    @State private var editFailed = false
    @AccessibilityFocusState private var focusedBook: String?
    private var language: OfflineMapLanguage { .preferred }

    var body: some View {
        let index = ReadingPlacesIndex(journal: journal, year: year, query: query, locale: OfflineMapLanguage.preferred.locale)
        let place = journal.isAvailable ? index.place(placeID) : nil
        let shown = place?.children.first { $0.id == childID } ?? place
        NavigationStack(path: $path) {
            ScrollView {
                if let place, let shown {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: place.title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("readingPlaceSheetTitle")
                                if let wider = place.wider {
                                    Text(verbatim: wider).font(.headline).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("readingPlaceSheetWhere")
                                }
                                Text(verbatim: [
                                    ReadingPlacesText.count(shown.books.count, "book"),
                                    ReadingPlacesText.count(shown.visits.count, "visit"),
                                    ReadingPlacesText.dates(shown.visits),
                                ].joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("readingPlaceSheetSummary")
                            }
                            Spacer(minLength: 0)
                            if shown.areas.count == 1, let area = shown.areas.first { areaActions(area) }
                        }
                        if place.children.count > 1 {
                            Picker("Area", selection: $childID) {
                                Text("All areas").tag(Optional<String>.none)
                                ForEach(place.children) { child in Text(verbatim: child.title).tag(Optional(child.id)) }
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("readingPlaceSheetArea")
                            .accessibilityHint(Text(verbatim: language.text(
                                "Select an area to show its reading places actions.",
                                "选择一个区域以显示阅读地点操作。", "選擇一個區域以顯示閱讀地點操作。"
                            )))
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(shown.books) { book in
                                bookRow(book)
                                if book.id != shown.books.last?.id { Divider() }
                            }
                        }
                        .padding(.horizontal, 16)
                        .background(theme.surface, in: .rect(cornerRadius: 15))
                    }
                    .padding(20)
                } else {
                    ContentUnavailableView("Place unavailable", systemImage: "map")
                }
            }
            .background(theme.canvas.ignoresSafeArea())
            .readingPlacesPrivacyShield()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } } }
            .accessibilityAction(.escape) { dismiss() }
            .accessibilityIdentifier("readingPlaceSheet")
            .navigationDestination(for: String.self) { fingerprint in
                if let book = shown?.books.first(where: { $0.id == fingerprint }) {
                    bookDestination(book)
                } else {
                    ContentUnavailableView("Place unavailable", systemImage: "map")
                }
            }
        }
        .sheet(item: $rename) { area in
            ReadingPlaceRenameView(areaID: area.id, personalName: area.personalName)
        }
        .confirmationDialog(
            language.text("Delete this place?", "删除这个地点？", "刪除這個地點？"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { area in
            Button(role: .destructive) { deletePlace(area) } label: {
                Text(verbatim: language.text("Delete this place and its visits", "删除地点及其阅读记录", "刪除地點及其閱讀記錄"))
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(verbatim: language.text("Your books and highlights stay in Leaf.", "书籍和高亮标记会保留在 Leaf 中。", "書籍和醒目提示會保留在 Leaf 中。"))
        }
        .alert("Could not change this place", isPresented: $editFailed) { Button("OK", role: .cancel) {} }
        .onChange(of: path) { old, new in
            if !old.isEmpty, new.isEmpty { focusedBook = lastBookID }
        }
    }

    private func areaActions(_ area: ReadingArea) -> some View {
        Menu {
            Button { rename = area } label: {
                Text(verbatim: language.text("Rename place", "重命名地点", "重新命名地點"))
            }
            Button {
                if journal.setHidden(true, area: area.id) { dismiss() }
                else { editFailed = true }
            } label: {
                Text(verbatim: language.text("Hide place", "隐藏地点", "隱藏地點"))
            }
            Button(role: .destructive) { deleting = area } label: {
                Text(verbatim: language.text("Delete place", "删除地点", "刪除地點"))
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text(verbatim: language.text("Place actions", "地点操作", "地點操作")))
        .accessibilityIdentifier("readingPlaceActions")
    }

    private func deletePlace(_ area: ReadingArea) {
        capture.finishBeforeHistoryChange()
        guard journal.delete(area: area.id) else { editFailed = true; return }
        dismiss()
    }

    private func bookRow(_ record: AreaBook) -> some View {
        let book = library.books.first { $0.fingerprint == record.id }
        let title = book?.title ?? (record.edition.title.isEmpty ? "Unknown book" : record.edition.title)
        let ranges = record.visits.map { visit in
            [visit.label, visit.range.display].compactMap { $0 }.joined(separator: " · ")
        }.joined(separator: " · ")
        let modes = record.modes.count > 1 ? "Read and Listened" : record.modes.contains(.listened) ? "Listened" : "Read"
        let days = record.days.map(ReadingPlacesText.day).joined(separator: ", ")
        let highlights = ReadingPlacesText.count(book?.highlightsHere(record.visits).count ?? record.highlightCount, "highlight")
        let hasLocalFile = book.map(library.isDownloaded) ?? false
        let fileNotice = "Book file needed for preview"
        let metadata = [ranges, modes, days, highlights] + (hasLocalFile ? [] : [fileNotice])
        return Button {
            lastBookID = record.id
            path.append(record.id)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                if let book, let cover = library.coverURL(book),
                   let image = UIImage(contentsOfFile: cover.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 42, height: 56).clipShape(.rect(cornerRadius: 4))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "book.closed").font(.title3).foregroundStyle(theme.accent)
                        .frame(width: 42, height: 56)
                        .background(theme.accent.opacity(0.12), in: .rect(cornerRadius: 4))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: title).font(.system(.title3, design: .serif)).foregroundStyle(theme.foreground)
                    Text(verbatim: [ranges, modes].joined(separator: " · "))
                    Text(verbatim: [days, highlights].joined(separator: " · "))
                    if !hasLocalFile { Text(verbatim: fileNotice) }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.accent).accessibilityHidden(true)
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: metadata.joined(separator: ", ")))
        .accessibilityHint("Opens this book’s reading map")
        .accessibilityIdentifier("readingPlaceBook-\(title)")
        .accessibilityFocused($focusedBook, equals: record.id)
    }

    private func bookDestination(_ record: AreaBook) -> some View {
        // The book map resolves the latest area in this row to the pin that contains it.
        WhereIReadView(edition: record.id, focus: record.visits.last?.areaID)
    }
}
