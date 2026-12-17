import SwiftUI

struct GoalCandidatesSheet: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let year: Int
    let candidates: [FinishCandidate]
    let calendar: Calendar
    let save: ([FinishCandidate], [FinishCandidate]) -> Void
    @State private var selected: Set<String> = []

    var body: some View {
        let ordered = candidates.sorted { first, second in
            if first.uncertain != second.uncertain { return !first.uncertain }
            return first.day < second.day
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Leaf shows \(candidates.count) \(candidates.count == 1 ? "book" : "books") as finished in \(String(year)). Tick the ones to count.")
                VStack(spacing: 0) {
                    ForEach(ordered) { candidate in
                        if candidate.id != ordered.first?.id { Divider() }
                        candidateRow(candidate)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(theme.surface, in: .rect(cornerRadius: 18))

                Text("Leaf began dating finishes on 7 December 2026. Earlier dates are its best guess. Books removed or started again before today cannot be shown.")
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(theme.canvas)
        .navigationTitle("Books in \(String(year))")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Back") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save(candidates.filter { selected.contains($0.id) },
                         candidates.filter { !selected.contains($0.id) })
                }.accessibilityIdentifier("goalSave")
            }
        }
    }

    private func candidateRow(_ candidate: FinishCandidate) -> some View {
        let checked = selected.contains(candidate.id)
        let day = GoalWording.date(candidate.day, calendar: calendar)
        return Button {
            if checked { selected.remove(candidate.id) } else { selected.insert(candidate.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(checked ? theme.accent : .secondary)
                    .accessibilityHidden(true)
                GoalBookSwatch(fingerprint: candidate.book)
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.title).font(.system(.headline, design: .serif))
                    Text(candidate.uncertain ? "Around \(day) · date uncertain" : "Finished \(day)")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("goalCandidate-\(candidate.title)")
    }
}

/// Compact cover treatment for the two goal lists, including books removed from the Library.
struct GoalBookSwatch: View {
    let fingerprint: String
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if !textSize.isAccessibilitySize {
            let palette = LeafStyle.palettes[Int(fingerprint.prefix(4), radix: 16).map { $0 % LeafStyle.palettes.count } ?? 0]
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [palette.0, palette.0.opacity(0.72)], startPoint: .bottom, endPoint: .top))
                .overlay(alignment: .leading) { Rectangle().fill(.black.opacity(0.14)).frame(width: 3) }
                .clipShape(.rect(cornerRadius: 3))
                .frame(width: 34, height: 50)
                .accessibilityHidden(true)
        }
    }
}
