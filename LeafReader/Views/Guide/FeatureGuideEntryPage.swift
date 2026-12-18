import SwiftUI

struct FeatureGuideArea: View {
    let area: FeatureGuideManifest.Area
    let entries: [FeatureGuideEntry]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                FeatureGuideTitle(title: area.name)
                FeatureGuideCard {
                    ForEach(entries) { entry in
                        if entry.id != entries.first?.id { Divider().padding(.leading, 16) }
                        NavigationLink(value: FeatureGuideRoute.entry(entry.id)) {
                            FeatureGuideTeaser(entry: entry, areaName: nil)
                                .padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("guide-entry-\(entry.id)")
                    }
                }
            }
            .guideColumn()
            .padding(.vertical, 12)
        }
        .guidePage()
    }
}

/// A settings page’s entry, read-only, presented over that page.
struct FeatureGuideHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize

    let catalog: FeatureGuideCatalog
    let entry: FeatureGuideEntry

    var body: some View {
        NavigationStack {
            helpPage(entry)
                .navigationDestination(for: FeatureGuideRoute.self) { route in
                    if case .entry(let id) = route, let related = catalog.entry(id: id) {
                        helpPage(related)
                    }
                }
        }
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func helpPage(_ entry: FeatureGuideEntry) -> some View {
        FeatureGuideEntryPage(catalog: catalog, entry: entry, open: { _ in nil }, showsAsHelp: true)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
    }
}

struct FeatureGuideEntryPage: View {
    @Environment(\.leafTheme) private var theme
    @State private var showsDetail = false

    let catalog: FeatureGuideCatalog
    let entry: FeatureGuideEntry
    let open: (FeatureGuideDestination) -> (() -> Void)?
    var showsAsHelp = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    if let area = catalog.area(id: entry.area) {
                        Text(verbatim: area.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.guideAccent)
                    }
                    FeatureGuideTitle(title: entry.english.title, serif: true)
                        .accessibilityIdentifier("guide-entry-title")
                    ForEach(Array(entry.english.summary.enumerated()), id: \.offset) { _, sentence in
                        Text(verbatim: sentence)
                    }
                }

                FeatureGuideCard {
                    section("Where", lines: entry.english.where)
                    Divider().padding(.horizontal, 16)
                    section("Default", lines: entry.english.default)
                    Divider().padding(.horizontal, 16)
                    section("Limits", lines: entry.english.limits)
                    Divider().padding(.horizontal, 16)
                    if let sent = entry.english.sent {
                        section("Sent", lines: sent)
                        Divider().padding(.horizontal, 16)
                    }
                    section("Kept", lines: entry.english.kept)
                    Divider().padding(.horizontal, 16)
                    section("Since", lines: entry.english.since)
                    if let destination = entry.destination, let action = open(destination) {
                        Divider().padding(.horizontal, 16)
                        Button(action: action) {
                            FeatureGuideIndexRow(title: "Open \(destination.guideControlName)", value: nil)
                                .foregroundStyle(theme.guideAccent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("guide-open-\(destination.rawValue)")
                    } else if !showsAsHelp, let reason = entry.destination?.unavailableReason {
                        Divider().padding(.horizontal, 16)
                        Text(verbatim: reason)
                            .guideRow()
                            .accessibilityIdentifier("guide-open-unavailable")
                    }
                }

                if let detail = entry.english.moreDetail, !detail.isEmpty {
                    FeatureGuideCard {
                        DisclosureGroup(isExpanded: $showsDetail) {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(Array(detail.enumerated()), id: \.offset) { _, block in
                                    switch block {
                                    case .paragraph(let text):
                                        Text(verbatim: text)
                                    case .stack(let heading, let lines):
                                        VStack(alignment: .leading, spacing: 8) {
                                            FeatureGuideHeading(title: heading)
                                            values(lines)
                                        }
                                    }
                                }
                            }
                            .padding(.bottom, 14)
                        } label: {
                            Text("More detail")
                                .font(.headline)
                                .frame(minHeight: 44)
                        }
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("guide-more-detail")
                    }
                }

                let related = entry.related.compactMap { catalog.entry(id: $0) }
                if !related.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        FeatureGuideHeading(title: "Related entries")
                        FeatureGuideCard {
                            ForEach(related) { other in
                                if other.id != related.first?.id { Divider().padding(.leading, 16) }
                                NavigationLink(value: FeatureGuideRoute.entry(other.id)) {
                                    FeatureGuideTeaser(entry: other, areaName: catalog.area(id: other.area)?.name)
                                        .padding(.horizontal, 16)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("guide-related-\(other.id)")
                            }
                        }
                    }
                }
            }
            .guideColumn()
            .padding(.vertical, 14)
        }
        .guidePage(title: showsAsHelp ? "Leaf guide" : "")
    }

    private func section(_ title: String, lines: [FeatureGuideEntry.Line]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(.headline)
                .foregroundStyle(theme.guideAccent)
                .accessibilityAddTraits(.isHeader)
            values(lines, sectionLabel: title)
        }
        .guideRow()
    }

    private func values(_ lines: [FeatureGuideEntry.Line], sectionLabel: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: 3) {
                    if line.label != sectionLabel {
                        Text(verbatim: line.label).font(.subheadline.weight(.medium))
                    }
                    Text(verbatim: line.value)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

extension FeatureGuideDestination {
    var guideControlName: String {
        switch self {
        case .iCloud: "iCloud"
        case .places: "Where I read"
        case .history: "Reading history"
        case .floatingButton: "Floating button"
        case .ai: "AI settings"
        case .nyt: "NYT Books connection"
        case .websiteLog: "Z-Library website log"
        case .visitsKeptApart: "Where I read: visits kept apart"
        case .goals: "Reading goals"
        }
    }

    /// Shown instead of “Open …” while the page cannot be opened. The other pages always can.
    var unavailableReason: String? {
        switch self {
        case .goals:
            "Reading goals can’t be opened now, because Leaf could not read your goals file or a newer version of Leaf saved it. Try again when the phone is unlocked or after updating Leaf."
        case .iCloud, .places, .history, .floatingButton, .ai, .nyt, .websiteLog, .visitsKeptApart:
            nil
        }
    }
}
