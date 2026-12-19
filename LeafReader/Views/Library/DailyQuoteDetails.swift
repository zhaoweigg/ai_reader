import SwiftUI

/// The whole quote, where it comes from, and what can be done with it. It keeps the day it was
/// opened on until it is closed; only a change of language changes the line.
struct DailyQuoteDetails: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dailyQuotes) private var quotes
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @AppStorage(DailyQuoteChoice.defaultsKey) private var choice = DailyQuoteChoice.both
    let moment: DailyQuoteMoment
    /// Closes the details, then opens the book or the search.
    let onBook: (DailyQuoteBook) -> Void
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let quote = quotes.quote(choice, on: moment)
        VStack(spacing: 0) {
            header.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            ScrollView {
                if let quote {
                    content(quote).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(theme.canvas.ignoresSafeArea())
        .presentationBackground(theme.canvas)
        .presentationDragIndicator(.visible)
        // As tall as the quote and its source need, and the whole screen for large text.
        .presentationDetents([contentHeight > 0 ? .height(headerHeight + contentHeight) : .large])
        // Off, here or on another device, closes the details; so does a language with no quote this day.
        .onChange(of: quote == nil, initial: true) { _, gone in if gone { dismiss() } }
    }

    private var header: some View {
        Text("quote.title").font(.headline).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 48)
            .overlay(alignment: .trailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34).background(theme.surface, in: .circle)
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("quote.close"))
                .accessibilityIdentifier("closeDailyQuote")
            }
            .frame(minHeight: 44)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, 18).padding(.top, 18)
    }

    private func content(_ quote: DailyQuote) -> some View {
        let wording = DailyQuoteWording(quote: quote)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(DailyQuoteWording.heading(moment.day)).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("dailyQuoteDate")
                Text(wording.inItsLanguage(quote.words)).modifier(DailyQuoteWords(language: quote.language, style: .title2))
                    .accessibilityIdentifier("dailyQuoteWords")
                person(quote, wording)
                if let meaning = quote.meaning {
                    Text(wording.inItsLanguage(meaning)).font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("dailyQuoteMeaning")
                }
            }
            .typesettingLanguage(.init(identifier: quote.language.rawValue))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            card {
                ForEach(wording.rows) { row in
                    if row.id != wording.rows.first?.id { Divider() }
                    source(row, wording)
                }
            }
            card {
                ShareLink(item: DailyQuoteWording.shared(quote)) { action("quote.share", icon: "square.and.arrow.up") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shareDailyQuote")
                if let book = DailyQuoteBook.row(for: quote, in: library.books, isDownloaded: library.isDownloaded) {
                    Divider().padding(.leading, 54)
                    find(book, quote, wording)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                card { DailyQuoteChoiceMenu(choice: $choice) }
                Text("quote.choice.sync").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18)
            }
        }
        .padding(.horizontal, 22).padding(.top, 2).padding(.bottom, 20)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    private func person(_ quote: DailyQuote, _ wording: DailyQuoteWording) -> some View {
        (Text(wording.inItsLanguage(quote.person.name)).font(.headline)
            + Text(verbatim: quote.person.years.map { " " + $0 } ?? "").font(.subheadline).foregroundStyle(.secondary))
            .accessibilityIdentifier("dailyQuotePerson")
    }

    private func source(_ row: DailyQuoteWording.Row, _ wording: DailyQuoteWording) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            Text(row.label).foregroundStyle(.secondary)
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            Text(row.isQuoted ? wording.inItsLanguage(row.value) : AttributedString(row.value)).italic(row.isTitle)
                .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .modifier(CardRow())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dailyQuoteRow-\(row.id)")
    }

    private func find(_ book: DailyQuoteBook, _ quote: DailyQuote, _ wording: DailyQuoteWording) -> some View {
        Button { onBook(book) } label: {
            switch book {
            case .open: action("quote.open", icon: "book", leads: true)
            case .find: action("quote.find", icon: "magnifyingglass", detail: searched(quote, wording), leads: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(book.isOpen ? "openDailyQuoteBook" : "findDailyQuoteBook")
    }

    /// "Searches Z-Library for Walden and Henry David Thoreau", with the title as the quote's language writes it.
    private func searched(_ quote: DailyQuote, _ wording: DailyQuoteWording) -> AttributedString? {
        guard let book = quote.book else { return nil }
        let title = wording.title(book.title)
        var text = AttributedString(String(format: DailyQuoteWording.localized("quote.find.detail"), title, book.author))
        if quote.language == .english, let range = text.range(of: title) { text[range].inlinePresentationIntent = .emphasized }
        return text
    }

    private func action(_ title: LocalizedStringKey, icon: String, detail: AttributedString? = nil, leads: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).foregroundStyle(theme.accent).frame(minWidth: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(theme.accent)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if leads { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.accent) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .modifier(CardRow())
    }

    private func card(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0, content: rows).background(theme.surface, in: .rect(cornerRadius: 22))
    }
}

private struct CardRow: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
    }
}

private extension DailyQuoteBook {
    var isOpen: Bool { if case .open = self { true } else { false } }
}

extension DailyQuoteChoice {
    /// The two languages by their own names.
    var title: Text {
        switch self {
        case .both: Text("quote.both")
        case .english: Text(verbatim: "English")
        case .chinese: Text(verbatim: "中文")
        case .off: Text("quote.off")
        }
    }
}

/// The same four choices as in Settings, as a row of the details.
private struct DailyQuoteChoiceMenu: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var choice: DailyQuoteChoice

    var body: some View {
        Menu {
            Picker("quote.choice", selection: $choice) {
                ForEach(DailyQuoteChoice.allCases, id: \.self) { $0.title.tag($0) }
            }
        } label: {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                      : AnyLayout(HStackLayout(spacing: 14))
            layout {
                Text("quote.choice").foregroundStyle(Color.primary)
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                HStack(spacing: 8) {
                    choice.title
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                .foregroundStyle(Color.secondary)
            }
            .multilineTextAlignment(.leading)
            .modifier(CardRow())
        }
        .accessibilityLabel(Text("quote.choice"))
        .accessibilityValue(choice.title)
        .accessibilityIdentifier("dailyQuoteChoice")
    }
}

/// Settings › Library.
struct DailyQuoteSettingsSection: View {
    @AppStorage(DailyQuoteChoice.defaultsKey) private var choice = DailyQuoteChoice.both

    var body: some View {
        Section {
            Picker(selection: $choice) {
                ForEach(DailyQuoteChoice.allCases, id: \.self) { $0.title.tag($0) }
            } label: {
                Label("quote.title", systemImage: "quote.opening")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("dailyQuoteSetting")
        } header: {
            Text("quote.settings.section")
        } footer: {
            Text("quote.settings.footer")
        }
    }
}
