import SwiftUI

/// Present this view on the caller's NavigationStack. A fresh push starts a fresh guide session.
struct FeatureGuideHome: View {
    @Environment(\.leafTheme) private var theme
    @Binding private var path: NavigationPath
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var searchReturnDepth: Int?

    let catalog: FeatureGuideCatalog
    let availableDestinations: Set<FeatureGuideDestination>
    let onOpen: (FeatureGuideDestination) -> Void
    private let search: FeatureGuideSearch

    init(
        catalog: FeatureGuideCatalog,
        path: Binding<NavigationPath>,
        availableDestinations: Set<FeatureGuideDestination> = Set(FeatureGuideDestination.allCases),
        onOpen: @escaping (FeatureGuideDestination) -> Void
    ) {
        self.catalog = catalog
        _path = path
        self.availableDestinations = availableDestinations
        self.onOpen = onOpen
        search = FeatureGuideSearch(
            entries: catalog.entries,
            areaNames: Dictionary(uniqueKeysWithValues: catalog.orderedAreas.map { ($0.id, $0.name) })
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .guideColumn()
                .padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if FeatureGuideSearch.isEmpty(query) {
                        newInLeaf
                        areas
                    } else {
                        let results = search.results(for: query)
                        if results.isEmpty {
                            noResults
                            areas
                        } else {
                            searchResults(results)
                        }
                    }
                }
                .guideColumn()
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("guide-scroll")
        }
        .guidePage(title: "Leaf guide", displayMode: FeatureGuideSearch.isEmpty(query) ? .large : .inline)
        .navigationDestination(for: FeatureGuideRoute.self) { route in
            page(for: route)
        }
        .onChange(of: path.count) { restoreFocusIfReturning() }
        .onAppear(perform: restoreFocusIfReturning)
    }

    private func restoreFocusIfReturning() {
        if searchReturnDepth == path.count {
            searchReturnDepth = nil
            searchFocused = true
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)
            TextField(
                "Search the guide", text: $query,
                prompt: Text("Search the guide").foregroundStyle(theme.foreground.opacity(0.76))
            )
            .accessibilityLabel("Search the guide")
            .accessibilityIdentifier("guide-search")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($searchFocused)
            .onSubmit { searchFocused = false }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("guide-search-reset")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 0)
        .frame(minHeight: 46)
        .background(theme.surface, in: .rect(cornerRadius: 13))
    }

    @ViewBuilder
    private var newInLeaf: some View {
        let recent = catalog.newEntries
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                FeatureGuideHeading(title: "New in Leaf", column: "Added in")
                FeatureGuideCard {
                    ForEach(recent) { entry in
                        if entry.id != recent.first?.id { Divider().padding(.leading, 16) }
                        homeLink(.entry(entry.id), identifier: "guide-new-\(entry.id)") {
                            FeatureGuideIndexRow(title: entry.english.title, value: entry.firstVersion?.description)
                        }
                        .accessibilityLabel(Text(verbatim: entry.english.title))
                        .accessibilityValue(Text(verbatim: entry.firstVersion.map { "Added in \($0)" } ?? ""))
                    }
                }
            }
        }
    }

    private var areas: some View {
        Group {
            if let overview = catalog.area(id: catalog.manifest.overviewArea) {
                FeatureGuideCard { areaLink(overview, showsCount: false) }
            }
            ForEach(catalog.manifest.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    FeatureGuideHeading(title: group.name, column: "Entries")
                    FeatureGuideCard {
                        ForEach(group.areas.compactMap { catalog.area(id: $0) }) { area in
                            if area.id != group.areas.first { Divider().padding(.leading, 16) }
                            areaLink(area, showsCount: true)
                        }
                    }
                }
            }
        }
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 4) {
            FeatureGuideHeading(title: "No guide entries found")
            Button("Clear search") {
                query = ""
                searchFocused = false
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("guide-clear-no-results")
        }
    }

    private func searchResults(_ results: [FeatureGuideEntry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text(results.count == 1 ? "1 guide entry" : "\(results.count) guide entries")
                .font(.subheadline)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            ForEach(results) { entry in
                if entry.id != results.first?.id { Divider() }
                homeLink(.entry(entry.id), identifier: "guide-result-\(entry.id)") {
                    FeatureGuideTeaser(entry: entry, areaName: catalog.area(id: entry.area)?.name)
                }
            }
        }
    }

    private func areaLink(_ area: FeatureGuideManifest.Area, showsCount: Bool) -> some View {
        let count = catalog.entries(in: area.id).count
        return homeLink(.area(area.id), identifier: "guide-area-\(area.id)") {
            FeatureGuideIndexRow(title: area.name, value: showsCount ? String(count) : nil)
        }
        .accessibilityLabel(Text(verbatim: area.name))
        .accessibilityValue(showsCount ? Text(count == 1 ? "1 entry" : "\(count) entries") : Text(""))
    }

    private func homeLink<Label: View>(
        _ route: FeatureGuideRoute, identifier: String, @ViewBuilder label: () -> Label
    ) -> some View {
        Button {
            searchReturnDepth = searchFocused ? path.count : nil
            path.append(route)
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func page(for route: FeatureGuideRoute) -> some View {
        switch route {
        case .area(let id):
            if let area = catalog.area(id: id) {
                FeatureGuideArea(area: area, entries: catalog.entries(in: id))
            }
        case .entry(let id):
            if let entry = catalog.entry(id: id) {
                FeatureGuideEntryPage(catalog: catalog, entry: entry, open: { destination in
                    availableDestinations.contains(destination) ? { onOpen(destination) } : nil
                })
            }
        }
    }
}

extension FeatureGuideCatalog {
    func area(id: String) -> FeatureGuideManifest.Area? {
        orderedAreas.first { $0.id == id }
    }
}

enum FeatureGuideRoute: Hashable {
    case area(String)
    case entry(String)
}
