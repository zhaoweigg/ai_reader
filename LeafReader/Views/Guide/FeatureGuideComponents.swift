import SwiftUI

extension ReadingTheme {
    // Paper's usual accent is too light for small text directly on its canvas.
    var guideAccentHex: String { self == .paper ? "#226F63" : accentHex }
    var guideAccent: Color { Color(hex: guideAccentHex) }
}

extension View {
    func guideColumn() -> some View {
        padding(.horizontal, 20)
            .frame(maxWidth: 660, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    func guideRow() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    func guidePage(title: String = "", displayMode: NavigationBarItem.TitleDisplayMode = .inline) -> some View {
        modifier(FeatureGuidePageStyle(title: title, displayMode: displayMode))
    }
}

private struct FeatureGuidePageStyle: ViewModifier {
    @Environment(\.leafTheme) private var theme
    let title: String
    let displayMode: NavigationBarItem.TitleDisplayMode

    func body(content: Content) -> some View {
        content
            .foregroundStyle(theme.foreground)
            .background(theme.canvas.ignoresSafeArea())
            .tint(theme.guideAccent)
            .toolbarBackground(theme.canvas, for: .navigationBar)
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(displayMode)
    }
}

struct FeatureGuideCard<Content: View>: View {
    @Environment(\.leafTheme) private var theme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: .rect(cornerRadius: 16))
    }
}

struct FeatureGuideTitle: View {
    let title: String
    var serif = false

    var body: some View {
        Text(verbatim: title)
            .font(.system(.largeTitle, design: serif ? .serif : .default, weight: .bold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct FeatureGuideHeading: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    var column: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let column, !textSize.isAccessibilitySize {
                Spacer()
                Text(verbatim: column)
                    .font(.subheadline)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct FeatureGuideIndexRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let value: String?

    var body: some View {
        HStack(spacing: 12) {
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(verbatim: title)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(verbatim: value)
                        .font(.subheadline.monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            FeatureGuideChevron()
        }
        .guideRow()
    }
}

struct FeatureGuideTeaser: View {
    @Environment(\.leafTheme) private var theme
    let entry: FeatureGuideEntry
    let areaName: String?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let areaName {
                    Text(verbatim: areaName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.guideAccent)
                }
                Text(verbatim: entry.english.title)
                    .font(.headline)
                if let hint = entry.english.summary.first {
                    Text(verbatim: hint)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            FeatureGuideChevron()
        }
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct FeatureGuideChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .opacity(0.70)
            .accessibilityHidden(true)
    }
}
