import SwiftUI

struct PortionFeedbackRow: View {
    @Environment(\.leafTheme) private var theme
    let question: PortionFeedback.Question
    let onAnswer: (PortionFeedback.Response) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(question.minutes == 1 ? "For the same minute next time?" : "For the same \(question.minutes) minutes next time?")
                    .font(.subheadline)
                    .accessibilityIdentifier("portionFeedbackQuestion")
                Spacer(minLength: 0)
                Button {
                    onAnswer(.dismiss)
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline)
                        .foregroundStyle(theme.foreground.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss reading pace question")
                .accessibilityIdentifier("portionFeedbackDismiss")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { choices(singleLine: true) }
                VStack(spacing: 8) { choices(singleLine: false) }
            }
        }
        .foregroundStyle(theme.foreground)
        .padding(14)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func choices(singleLine: Bool) -> some View {
        answer("Less text", response: .lessText, id: "portionFeedbackLess", singleLine: singleLine)
        answer("About right", response: .aboutRight, id: "portionFeedbackAboutRight", singleLine: singleLine)
        answer("More text", response: .moreText, id: "portionFeedbackMore", singleLine: singleLine)
    }

    private func answer(_ title: LocalizedStringKey, response: PortionFeedback.Response, id: String, singleLine: Bool) -> some View {
        Button {
            onAnswer(response)
        } label: {
            Text(title)
                .font(.subheadline)
                .fixedSize(horizontal: singleLine, vertical: true)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(theme.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
