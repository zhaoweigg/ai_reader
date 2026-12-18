import SwiftUI

struct ReadingGoalsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @Environment(\.readingHistory) private var history
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var visibility: GoalLibraryVisibility
    @EnvironmentObject private var reminder: GoalReminder
    @AppStorage("goals.showPace") private var savedShowPace = true

    let goals: any ReadingGoalQuerying
    var initialYear: Int? = nil
    var editsOneYear = false

    @State private var draft: Draft?
    @State private var candidates: [FinishCandidate] = []
    @State private var choosingBooks = false
    @State private var saveError: String?
    @State private var syncState: GoalSyncState = .off
    @ScaledMetric(relativeTo: .largeTitle) private var targetSize = 44.0

    private struct Draft {
        var year: Int
        var original: BooksGoalSummary?
        var target: Int
        var showOnLibrary: Bool
        var showPace: Bool
        /// Saved with Save, dropped with Cancel; asking for permission is the only thing it does before.
        var reminder: GoalReminderSetting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let draft {
                        targetCard(draft)
                        displayCard(draft)
                        if let history {
                            WeekGoalRow(history: history)
                                .padding(.horizontal, 16)
                                .background(theme.surface, in: .rect(cornerRadius: 18))
                        }
                        Text(draft.year > goals.today.year
                             ? "The tile appears on 1 January. You can change these settings on this iPhone."
                             : "You can change these settings on this iPhone.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.top, 4)
                    }
                }
                .padding(20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(theme.canvas)
            .navigationTitle("Reading goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: beginSave).disabled(draft == nil)
                        .accessibilityIdentifier("goalSave")
                }
            }
            .navigationDestination(isPresented: $choosingBooks) {
                if let draft {
                    GoalCandidatesSheet(year: draft.year, candidates: candidates, calendar: goals.calendar) {
                        save(draft, count: $0, leaveOut: $1)
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            if draft == nil { select(initialYear ?? offeredYears[0], showPace: savedShowPace) }
            syncState = goals.syncState
        }
        .onReceive(goals.changes) { syncState = goals.syncState }
        .alert("Reading goals", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var offeredYears: [Int] {
        let today = goals.today
        return today.month == 12 ? [today.year + 1, today.year] : [today.year]
    }

    private func select(_ year: Int, showPace: Bool) {
        let existing = goals.summary(year: year, library: library.books)
        draft = Draft(year: year, original: existing, target: existing?.target ?? 12,
                      showOnLibrary: existing.map(visibility.shows) ?? true, showPace: showPace,
                      reminder: reminder.setting(for: GoalReminderSetting.key(year: year, generation: existing?.generation ?? 0)))
    }

    private func targetCard(_ draft: Draft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                       : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text("Books in a year").font(.headline)
                if !editsOneYear, offeredYears.count > 1 {
                    if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Picker("Goal year", selection: Binding(get: { draft.year }, set: { select($0, showPace: draft.showPace) })) {
                        ForEach(offeredYears.sorted(), id: \.self) { year in Text(String(year)).tag(year) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: textSize.isAccessibilitySize ? .infinity : 150)
                }
            }
            Text("How many books would you like to finish in \(String(draft.year))?")
            HStack {
                Text(String(draft.target))
                    .font(.system(size: targetSize, design: .serif))
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Stepper("Book target", value: Binding(get: { draft.target }, set: { self.draft?.target = $0 }),
                        in: ReadingGoalRules.targets)
                .labelsHidden()
                .accessibilityIdentifier("goalTarget")
            }
            if let preview = editedPreview(draft) {
                let pace = GoalPace.books(preview, today: goals.today, calendar: goals.calendar)
                VStack(alignment: .leading, spacing: 4) {
                    Text(GoalWording.line(preview, pace: draft.showPace ? pace.word : nil))
                        .font(.subheadline.weight(.semibold))
                    if draft.showPace, let wayForward = GoalWording.wayForward(pace) {
                        Text(wayForward).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("goalEditPreview")
            }
            Text("Counts books in Leaf that you finish or mark as finished. Leaf keeps a short list of them, with title and author, even after a book leaves your library.")
                .font(.subheadline)
            syncLine
        }
        .padding(16)
        .background(theme.surface, in: .rect(cornerRadius: 18))
    }

    @ViewBuilder private var syncLine: some View {
        if syncState == .off {
            VStack(alignment: .leading, spacing: 4) {
                Text("On this iPhone and in its backup")
                NavigationLink {
                    ICloudSyncView()
                } label: {
                    Text("Set up sync")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
            }
            .font(.subheadline)
            .accessibilityIdentifier("goalSyncLine")
        } else {
            Text(syncState == .synced ? "Syncs with your Leaf folder in iCloud Drive" : "Changes waiting to sync")
                .font(.subheadline)
                .foregroundStyle(theme.accent)
                .accessibilityIdentifier("goalSyncLine")
        }
    }

    private func displayCard(_ draft: Draft) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if draft.original?.phase != .closed {
                Toggle(isOn: Binding(get: { draft.showOnLibrary }, set: { self.draft?.showOnLibrary = $0 })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Show on Library")
                        Text(libraryPreview(draft)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 13)
                .accessibilityIdentifier("goalShowOnLibrary")
                Divider()
            }
            Toggle(isOn: Binding(get: { draft.showPace }, set: { self.draft?.showPace = $0 })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Show pace")
                    Text("Ahead, On track or Behind an even pace").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 13)
            .accessibilityIdentifier("goalShowPace")
            if draft.original?.phase != .closed {
                Divider()
                GoalReminderRow(draft: Binding(get: { self.draft?.reminder ?? draft.reminder }, set: { self.draft?.reminder = $0 }),
                                year: draft.year)
            }
        }
        .padding(.horizontal, 16)
        .background(theme.surface, in: .rect(cornerRadius: 18))
    }

    private func editedPreview(_ draft: Draft) -> BooksGoalSummary? {
        guard var goal = draft.original, goal.phase == .open, goal.target != draft.target else { return nil }
        goal.target = draft.target
        return goal
    }

    private func libraryPreview(_ draft: Draft) -> String {
        let start = LocalDay(year: draft.year, month: 1, day: 1)
        var goal = draft.original ?? BooksGoalSummary(year: draft.year, generation: 0, target: draft.target,
                                                      paceStart: max(start, goals.today), phase: .open,
                                                      counted: [], waiting: [], countedBeforeStart: 0)
        goal.target = draft.target
        let startsLater = draft.year > goals.today.year
        goal.phase = .open
        let pace = GoalPace.books(goal, today: startsLater ? start : goals.today, calendar: goals.calendar)
        let label = GoalWording.tile(goal, pace: draft.showPace ? pace.word : nil)
        return startsLater ? "From 1 Jan: \(label)" : label
    }

    private func beginSave() {
        guard let draft else { return }
        if draft.original == nil {
            let finishes = goals.candidates(year: draft.year, library: library.books)
            if !finishes.isEmpty {
                candidates = finishes
                choosingBooks = true
                return
            }
        }
        save(draft, count: [], leaveOut: [])
    }

    private func save(_ draft: Draft, count: [FinishCandidate], leaveOut: [FinishCandidate]) {
        do {
            let existing = goals.summary(year: draft.year, library: library.books)
            guard existing?.generation == draft.original?.generation else {
                saveError = "This goal changed on another device. Reopen Reading goals to see the latest list."
                return
            }
            if let original = draft.original {
                if original.target != draft.target { try goals.setTarget(year: draft.year, draft.target) }
            } else {
                try goals.setGoal(year: draft.year, target: draft.target, count: count, leaveOut: leaveOut)
            }
            if let saved = goals.summary(year: draft.year, library: library.books), saved.phase != .closed {
                visibility.set(draft.showOnLibrary, for: saved)
                var setting = draft.reminder
                setting.goal = GoalReminderSetting.key(year: saved.year, generation: saved.generation)
                reminder.save(setting)
            }
            savedShowPace = draft.showPace
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
