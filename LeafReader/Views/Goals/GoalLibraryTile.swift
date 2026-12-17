import Combine
import SwiftUI

@MainActor
final class GoalLibraryVisibility: ObservableObject {
    private static let defaultsKey = "goals.showOnLibrary"
    private let defaults: UserDefaults
    @Published private var shown: [String: Bool]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        shown = defaults.dictionary(forKey: Self.defaultsKey) as? [String: Bool] ?? [:]
    }

    func shows(_ goal: BooksGoalSummary) -> Bool {
        shown["\(goal.year)#\(goal.generation)"] == true
    }

    func set(_ visible: Bool, for goal: BooksGoalSummary) {
        shown["\(goal.year)#\(goal.generation)"] = visible ? true : nil
        defaults.set(shown, forKey: Self.defaultsKey)
    }
}

struct GoalLibraryTile: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let goal: BooksGoalSummary
    let pace: PaceWord?
    let rowWidth: CGFloat
    let open: () -> Void

    var body: some View {
        let title = GoalWording.tile(goal, pace: pace)
        Button(action: open) {
            Group {
                if dynamicTypeSize.isAccessibilitySize, rowWidth > 0 {
                    // Allow a longer localized label to wrap at its full text size.
                    // Keep 32 points of the next tile visible in the sideways row.
                    titleText(title)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: max(1, rowWidth - 24 - 12 - 32 - 26), alignment: .leading)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "book").foregroundStyle(theme.accent).accessibilityHidden(true)
                        titleText(title).fixedSize()
                    }
                }
            }
            .padding(13).frame(minHeight: 44).frame(maxHeight: .infinity)
            .background(theme.surface, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(theme.accent, lineWidth: 2)
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(GoalWording.tileAccessibility(goal, pace: pace))
        .accessibilityIdentifier("openGoalBooks")
    }

    private func titleText(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
    }
}
