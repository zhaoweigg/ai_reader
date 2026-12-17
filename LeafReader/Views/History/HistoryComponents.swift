import SwiftUI

struct HistoryPage<Content: View>: View {
    @Environment(\.leafTheme) private var theme
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: 660, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .foregroundStyle(theme.foreground)
        .background(theme.canvas.ignoresSafeArea())
        .toolbarBackground(theme.canvas, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HistoryCard<Content: View>: View {
    @Environment(\.leafTheme) private var theme
    var outlined = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: .rect(cornerRadius: 16))
            .overlay {
                if outlined {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(theme.accent.opacity(0.6))
                        .allowsHitTesting(false)
                }
            }
    }
}

struct HistoryHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)
    }
}

struct HistoryWeekHeading: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .largeTitle) private var totalSize = 40.0
    let range: String
    let total: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Group {
                if textSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("This week")
                        Text(range)
                    }
                } else {
                    Text("This week · \(range)")
                }
            }
            .font(.footnote.weight(.bold)).textCase(.uppercase).historySecondaryForeground()
            Text(total).font(.system(size: totalSize, design: .serif))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("historyTotal")
            Text(detail).font(.subheadline).historySecondaryForeground()
                .accessibilityIdentifier("historyActiveDays")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct HistoryPair<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            leading.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

struct HistoryLegend: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let read: Int
    let listened: Int

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
            HistoryModeLabel(mode: .read, text: ReadingHistoryWording.mode(.read, minutes: read))
            HistoryModeLabel(mode: .listened, text: ReadingHistoryWording.mode(.listened, minutes: listened))
        }
        .font(.subheadline)
    }
}

struct HistoryModeLabel: View {
    let mode: HistoryMode
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            HistoryBarFill(kind: mode == .read ? .read : .listened)
                .frame(width: 12, height: 12)
                .clipShape(.rect(cornerRadius: 3)).accessibilityHidden(true)
            Text(text)
        }
    }
}

struct HistoryBarFill: View {
    enum Kind { case read, listened, questions }
    @Environment(\.leafTheme) private var theme
    let kind: Kind

    var body: some View {
        switch kind {
        case .read:
            Color(hex: theme.isDark ? "#2DA18B" : "#24776A")
        case .listened:
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                context.fill(Path(rect), with: .color(Color(hex: "#346D63")))
                var stripes = Path()
                for x in stride(from: -size.height, through: size.width, by: 8) {
                    stripes.move(to: CGPoint(x: x, y: size.height))
                    stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                }
                context.stroke(stripes, with: .color(Color(hex: "#A6DDCD")), lineWidth: 2.6)
            }
        case .questions:
            Color(hex: theme.isDark ? "#5C88B6" : "#3C6996")
        }
    }
}

struct HistoryStoredCover: View {
    let card: HistoryBookCard?
    let book: Book?
    var width: CGFloat = 34
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        Group {
            if let book, let coverURL = library.coverURL(book) {
                BookCover(book: book, coverURL: coverURL)
            } else {
                let index = book?.paletteIndex ?? Int(card?.fingerprint.prefix(4) ?? "", radix: 16).map { $0 % 5 } ?? 0
                let colors = LeafStyle.palettes[index]
                RoundedRectangle(cornerRadius: 3)
                    .fill(.linearGradient(colors: [colors.0, colors.0.opacity(0.8)], startPoint: .bottom, endPoint: .top))
                    .aspectRatio(0.68, contentMode: .fit)
            }
        }
        .frame(width: width).accessibilityHidden(true)
    }
}


extension View {
    func historySecondaryForeground() -> some View { modifier(HistorySecondaryForeground()) }
}

private struct HistorySecondaryForeground: ViewModifier {
    @Environment(\.leafTheme) private var theme

    func body(content: Content) -> some View {
        content.foregroundStyle(theme.foreground.opacity(0.76))
    }
}
