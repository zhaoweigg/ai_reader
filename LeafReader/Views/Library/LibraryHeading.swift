import SwiftUI

/// The top of the Library: the quote of the day, or the greeting with Off and on a day without
/// a quote. At the default text size both take the same height, so nothing below moves.
struct LibraryHeading: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dailyQuotes) private var quotes
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DailyQuoteChoice.defaultsKey) private var choice = DailyQuoteChoice.both
    @State private var moment: DailyQuoteMoment?
    @AccessibilityFocusState private var isFocused: Bool
    /// The day the open details were opened on. Midnight does not change it.
    @Binding var details: DailyQuoteMoment?
    let willOpen: () -> Void
    let onOpenBook: (UUID) -> Void
    let onFind: (String) -> Void
    @State private var pending: DailyQuoteBook?

    var body: some View {
        let moment = moment ?? quotes.today
        Group {
            if let quote = quotes.quote(choice, on: moment) {
                Button {
                    willOpen()
                    details = moment
                } label: {
                    DailyQuoteBlock(quote: quote)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    ShareLink(item: DailyQuoteWording.shared(quote)) { Label("quote.share", systemImage: "square.and.arrow.up") }
                    Button { choice = .off } label: { Label("quote.turnOff", systemImage: "eye.slash") }
                }
                .accessibilityLabel(Text(DailyQuoteWording(quote: quote).spoken))
                .accessibilityIdentifier("dailyQuote")
            } else {
                LibraryGreeting()
            }
        }
        .accessibilityFocused($isFocused)
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh() }
        .task(id: moment) {
            // Until midnight with the Library open; coming back to it also asks for the date.
            while !Task.isCancelled, quotes.today == moment {
                try? await Task.sleep(for: .seconds(max(0.5, moment.end.timeIntervalSince(quotes.now()))))
            }
            if !Task.isCancelled { refresh() }
        }
        .sheet(item: $details, onDismiss: closed) { moment in
            DailyQuoteDetails(moment: moment) { pending = $0; details = nil }
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
    }

    private func refresh() {
        let today = quotes.today
        if moment != today { moment = today }
    }

    private func closed() {
        let next = pending
        pending = nil
        switch next {
        case .open(let book)?: onOpenBook(book)
        case .find(let query)?: onFind(query)
        case nil: isFocused = true
        }
    }
}

struct LibraryGreeting: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("A little room\nto read.").font(.system(size: 39, weight: .regular, design: .serif)).tracking(-1.3)
            Text("Your books. Your pace.").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// The quote in the greeting's height, in the largest of three text styles that fits whole. When
/// none does, with larger text or a narrow screen, only who it is from shows, and a tap leads to
/// it.
struct DailyQuoteBlock: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let quote: DailyQuote
    /// The longest lines fit only with the credit moved closer.
    static let fits: [DailyQuoteLine.Fit] = [.init(style: .title), .init(style: .title2), .init(style: .title3), .init(style: .title3, gap: 3)]

    var body: some View {
        GreetingHeight {
            LibraryGreeting().hidden().accessibilityHidden(true)
            if textSize.isAccessibilitySize {
                DailyQuoteShortLine(quote: quote)
            } else {
                ViewThatFits(in: .vertical) {
                    ForEach(Self.fits, id: \.self) { DailyQuoteLine(quote: quote, fit: $0) }
                    DailyQuoteShortLine(quote: quote)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Gives its second view the size of the first, which is there only to be measured. The second
/// may be taller: the short line grows with the text.
private struct GreetingHeight: Layout {
    private func sizes(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (greeting: CGSize, content: CGSize) {
        let greeting = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return (greeting, subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: greeting.height)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (greeting, content) = sizes(proposal, subviews)
        return CGSize(width: max(greeting.width, content.width), height: max(greeting.height, content.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let greeting = sizes(ProposedViewSize(width: bounds.width, height: nil), subviews).greeting
        for (index, view) in subviews.enumerated() {
            view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: index == 0 ? nil : greeting.height))
        }
    }
}

struct DailyQuoteLine: View {
    struct Fit: Hashable {
        let style: Font.TextStyle
        var gap: CGFloat = 7
    }
    let quote: DailyQuote
    let fit: Fit

    var body: some View {
        let wording = DailyQuoteWording(quote: quote)
        VStack(alignment: .leading, spacing: fit.gap) {
            Text(quote.words).modifier(DailyQuoteWords(language: quote.language, style: fit.style))
            // The chevron stays with the last word.
            (Text(quote.person.name + wording.separator) + Text(wording.work).italic(wording.isItalic)
                + Text("\u{00A0}\u{00A0}\(Image(systemName: "chevron.right"))").font(.footnote.weight(.semibold)))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .typesettingLanguage(.init(identifier: quote.language.rawValue))
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The quote's words in serif. The system's serif has no Chinese characters, so a Chinese quote
/// takes one of the reader's own faces, whose lines need some room between them.
struct DailyQuoteWords: ViewModifier {
    private let language: DailyQuoteLanguage
    private let style: Font.TextStyle
    private let size: CGFloat
    @ScaledMetric private var leading: CGFloat

    init(language: DailyQuoteLanguage, style: Font.TextStyle) {
        self.language = language; self.style = style
        // The text styles' own sizes at the default text size.
        size = switch style { case .title: 28; case .title2: 22; default: 20 }
        _leading = ScaledMetric(wrappedValue: size * 0.25, relativeTo: style)
    }

    func body(content: Content) -> some View {
        if language == .chinese {
            content.font(.custom(ReaderTypeface.zhiSong.rawValue, size: size, relativeTo: style)).lineSpacing(leading)
        } else {
            content.font(.system(style, design: .serif))
        }
    }
}

struct DailyQuoteShortLine: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.leafTheme) private var theme
    let quote: DailyQuote

    var body: some View {
        HStack(spacing: 14) {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text("quote.short").fontWeight(.semibold)
                    Text(quote.person.name).foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Spacer(minLength: 0)
            } else {
                (Text("quote.short").fontWeight(.semibold) + Text(verbatim: " · " + quote.person.name).foregroundStyle(.secondary))
                    .font(.title3)
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.accent)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
