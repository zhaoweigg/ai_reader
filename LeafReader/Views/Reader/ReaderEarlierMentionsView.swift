import SwiftUI

struct ReaderEarlierMentionsView: View {
    @Environment(\.leafTheme) private var theme
    let request: ReaderEarlierMentionsRequest
    let load: () async throws -> ReaderEarlierMentions
    let visit: (ReaderEarlierMention) -> Void

    private enum State {
        case loading, results(ReaderEarlierMentions), failed
    }
    @SwiftUI.State private var state = State.loading

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("“\(request.term)”")
                    .font(.system(.title2, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                switch state {
                case .loading:
                    ProgressView("Finding earlier mentions…")
                case let .results(result):
                    if result.items.isEmpty {
                        Text(result.incomplete ? "No matches in the sections searched." : "No earlier mentions found.")
                    } else {
                        ForEach(result.items) { item in
                            Divider()
                            Button { visit(item) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.label).font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                                    Text(item.snippet).font(.system(.body, design: .serif)).foregroundStyle(theme.foreground)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityHint("Jumps to this mention in the book.")
                            .accessibilityIdentifier("earlierMentionResult")
                        }
                    }
                    if let notice = result.coverageNotice {
                        Text(notice).font(.footnote).accessibilityIdentifier("earlierMentionsIncomplete")
                    }
                case .failed:
                    Text("Earlier mentions could not be searched. Try selecting the term again.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22).padding(.vertical, 18)
        }
        .foregroundStyle(theme.foreground)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Earlier mentions")
        .accessibilityIdentifier("earlierMentions")
        .task {
            do {
                let result = try await load()
                try Task.checkCancellation()
                state = .results(result)
            } catch {
                if !Task.isCancelled { state = .failed }
            }
        }
    }
}
