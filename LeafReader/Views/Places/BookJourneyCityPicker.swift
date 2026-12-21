import SwiftUI

/// The preview owns these choices for one opening and resets them on any journal change.
struct BookJourneyCityPicker: View {
    @Environment(\.leafTheme) private var theme
    let candidates: [BookJourney.CityCandidate]
    let wording: BookJourneyCardWording
    @Binding var choice: BookJourney.CityChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: wording.text("chooseCities"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("bookJourneyChooseCities")

            ChipRows {
                ForEach(candidates) { city in
                    let selected = choice.chosen.contains(city.id)
                    Button {
                        choice.toggle(city.id, among: candidates)
                    } label: {
                        Label {
                            Text(verbatim: city.name)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: selected ? "checkmark" : "plus")
                                .accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .foregroundStyle(selected ? theme.onAccent : theme.foreground)
                        .background(selected ? theme.accent : theme.surface, in: .capsule)
                        .overlay { Capsule().strokeBorder(theme.foreground.opacity(selected ? 0 : 0.35)) }
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .disabled(!choice.canChoose(city.id))
                    .opacity(choice.canChoose(city.id) ? 1 : 0.5)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint(Text(verbatim: wording.text("cityLimit")))
                    .accessibilityIdentifier("bookJourneyCity")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: wording.text(choice.chosen.isEmpty ? "noCitiesSelected" : "citiesVisible"))
                Text(verbatim: wording.text("citiesExcluded"))
            }
            .font(.subheadline)
            .foregroundStyle(theme.foreground.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("bookJourneyCardPrivacyNote")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct ChipRows: Layout {
        private let spacing: CGFloat = 10

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            arrange(subviews, width: proposal.width ?? .infinity).size
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let arrangement = arrange(subviews, width: bounds.width)
            for (view, frame) in zip(subviews, arrangement.frames) {
                view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                           anchor: .topLeading, proposal: ProposedViewSize(frame.size))
            }
        }

        private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
            var frames: [CGRect] = []
            var x: CGFloat = 0
            var y: CGFloat = 0
            var rowHeight: CGFloat = 0
            var usedWidth: CGFloat = 0
            for view in subviews {
                let ideal = view.sizeThatFits(.unspecified)
                let size = ideal.width <= width ? ideal : view.sizeThatFits(.init(width: width, height: nil))
                if x > 0, x + size.width > width {
                    x = 0
                    y += rowHeight + spacing
                    rowHeight = 0
                }
                frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
                usedWidth = max(usedWidth, x + size.width)
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return (CGSize(width: usedWidth, height: y + rowHeight), frames)
        }
    }
}
