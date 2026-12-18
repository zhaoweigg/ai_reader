import SwiftUI

struct GoalBooksView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var visibility: GoalLibraryVisibility
    @AppStorage(PortionSettings.showPaceKey) private var showPace = true

    let goals: any ReadingGoalQuerying
    let year: Int
    @State private var goal: BooksGoalSummary?
    /// The goals of the years before this one, latest first.
    @State private var earlier: [BooksGoalSummary] = []
    @State private var syncState: GoalSyncState = .off
    @State private var today: LocalDay?
    @State private var showingPace = false
    @State private var editing = false
    @State private var confirmingErase = false
    @State private var mutationError: String?
    @State private var undo: GoalUndo?
    @ScaledMetric(relativeTo: .largeTitle) private var countSize = 43.0

    var body: some View {
        Group {
            if let goal, let today {
                let pace = GoalPace.books(goal, today: today, calendar: goals.calendar)
                countedList(goal, pace: pace, today: today)
            } else {
                ContentUnavailableView("No goal for \(String(year))", systemImage: "book")
            }
        }
        .background(theme.canvas)
        .navigationTitle("Books in \(String(year))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.canvas, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if let goal, goal.phase != .closed {
                ToolbarItem(placement: .topBarTrailing) { Button("Edit goal") { editing = true } }
            }
        }
        .sheet(isPresented: $editing) { ReadingGoalsSheet(goals: goals, initialYear: year, editsOneYear: true) }
        .onAppear(perform: refresh)
        .onReceive(goals.changes) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refresh() }
        .onChange(of: library.books) { refresh() }
        .onChange(of: scenePhase) { if scenePhase == .active { refresh() } }
        .onChange(of: showPace) { if !showPace { showingPace = false } }
        .confirmationDialog("End goal and erase this list?", isPresented: $confirmingErase, titleVisibility: .visible) {
            Button("Erase goal and list", role: .destructive, action: erase)
                .accessibilityIdentifier("confirmGoalErase")
        } message: {
            Text("This erases the goal and the counted list from your connected devices. Your books and reading history stay.")
        }
        .alert("Reading goals", isPresented: Binding(get: { mutationError != nil }, set: { if !$0 { mutationError = nil } })) {
            Button("OK", role: .cancel) { mutationError = nil }
        } message: {
            Text(mutationError ?? "")
        }
        .safeAreaInset(edge: .bottom) { undoBar }
        .task(id: undo) {
            guard undo != nil else { return }
            do {
                try await Task.sleep(for: .seconds(ContinueReadingRules.undoSeconds))
                undo = nil
            } catch is CancellationError {
                // A newer Take off replaces the earlier Undo.
            } catch {}
        }
    }

    /// The list rounds the corners of a row without a background too, so its text keeps clear of them.
    private static let clearRowInsets = EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20)

    private func countedList(_ goal: BooksGoalSummary, pace: BooksPace, today: LocalDay) -> some View {
        List {
            Section {
                heading(goal, pace: pace, today: today)
                    .listRowBackground(Color.clear)
                    .listRowInsets(Self.clearRowInsets)
            }
            if !goal.counted.isEmpty || !goal.waiting.isEmpty {
                Section {
                    ForEach(goal.counted.reversed()) { book in
                        countedRow(book, year: goal.year)
                    }
                    ForEach(goal.waiting) { candidate in
                        waitingRow(candidate, year: goal.year)
                    }
                }
                .listRowBackground(theme.surface)
            }
            if !goal.leftOut.isEmpty {
                Section("Left out") {
                    ForEach(goal.leftOut) { candidate in
                        leftOutRow(candidate, year: goal.year)
                    }
                }
                .listRowBackground(theme.surface)
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Reading a book again or removing it keeps it here. Undoing a finish removes only that finish. Each book counts once a year.")
                        .foregroundStyle(.secondary)
                    Text(syncDescription)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("goalSyncLine")
                    Button(role: .destructive) {
                        confirmingErase = true
                    } label: {
                        Text("End goal and erase this list")
                            .padding(.top, 5)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("goalErase")
                }
                .font(.subheadline)
                .listRowBackground(Color.clear)
                .listRowInsets(Self.clearRowInsets)
            }
            if !earlier.isEmpty {
                Section("Earlier years") {
                    ForEach(earlier, id: \.year) { past in
                        NavigationLink {
                            GoalBooksView(goals: goals, year: past.year)
                        } label: {
                            LabeledContent(String(past.year), value: past.count == 1 ? "1 book" : "\(past.count) books")
                        }
                        .accessibilityIdentifier("goalEarlierYear-\(past.year)")
                    }
                }
                .listRowBackground(theme.surface)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .contentMargins(.top, 4, for: .scrollContent)
        .leafFormStyle()
    }

    private func heading(_ goal: BooksGoalSummary, pace: BooksPace, today: LocalDay) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(goal.count > goal.target || goal.phase == .closed ? "\(goal.count)" : "\(goal.count) of \(goal.target)")
                .font(.system(size: countSize, design: .serif)).accessibilityIdentifier("goalBookCount")
            Text(goal.phase == .upcoming ? "Starts 1 Jan" : "books finished in \(String(year))")
                .foregroundStyle(.secondary)
            if goal.phase == .closed || goal.count > goal.target {
                Text(GoalWording.closedTarget(goal)).foregroundStyle(.secondary)
            }
            if goal.phase == .open {
                progress(goal, even: showPace && pace.word != nil ? pace.even : nil)
                if pace.met {
                    Text("Goal met").font(.subheadline.weight(.semibold))
                } else if showPace, let detail = GoalWording.paceDetail(pace) {
                    paceDetails(goal, pace: pace, today: today, detail: detail)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func progress(_ goal: BooksGoalSummary, even: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let portion = min(1, Double(goal.count) / Double(goal.target))
                let marker = width * min(1, max(0, (even ?? 0) / Double(goal.target)))
                ZStack(alignment: .topLeading) {
                    Capsule().fill(theme.accent.opacity(0.16)).frame(height: 10)
                    if portion > 0 {
                        Capsule().fill(theme.accent).frame(width: width * portion, height: 10)
                    }
                    if even != nil {
                        Capsule().fill(Color.primary).frame(width: 2, height: 19)
                            .position(x: min(max(1, marker), width - 1), y: 5)
                        if !textSize.isAccessibilitySize {
                            markerLabel.position(x: min(max(marker, 45), max(45, width - 45)), y: 26)
                        }
                    }
                }
            }
            .frame(height: even == nil || textSize.isAccessibilitySize ? 10 : 37)
            if even != nil, textSize.isAccessibilitySize { markerLabel }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var markerLabel: some View {
        Text("even pace").font(.caption2).foregroundStyle(.secondary)
            .accessibilityIdentifier("goalEvenPaceMark")
    }

    private func paceDetails(_ goal: BooksGoalSummary, pace: BooksPace, today: LocalDay, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                       : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(detail).font(.subheadline.weight(.semibold))
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button {
                    showingPace.toggle()
                } label: {
                    Label("How pace works", systemImage: showingPace ? "chevron.down" : "chevron.right")
                        .font(.subheadline)
                        .labelStyle(PaceHelpLabel())
                        .frame(minHeight: 44, alignment: .top)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(theme.accent)
                .accessibilityIdentifier("goalPaceHelp")
                .accessibilityValue(showingPace ? "Expanded" : "Collapsed")
            }
            if let forward = GoalWording.wayForward(pace) {
                Text(forward).font(.subheadline).foregroundStyle(.secondary)
            }
            if showingPace { paceExplanation(goal, pace: pace, today: today) }
        }
    }

    private func paceExplanation(_ goal: BooksGoalSummary, pace: BooksPace, today: LocalDay) -> some View {
        let start = GoalWording.date(goal.paceStart, calendar: goals.calendar, long: true)
        let end = GoalWording.date(LocalDay(year: year, month: 12, day: 31), calendar: goals.calendar, long: true)
        let lastDate = today.date(in: goals.calendar).flatMap { goals.calendar.date(byAdding: .day, value: -1, to: $0) }
        let yesterday = lastDate.map { GoalWording.date(LocalDay($0, calendar: goals.calendar), calendar: goals.calendar, long: true) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("How pace works").font(.headline)
            if goal.countedBeforeStart > 0 {
                Text("You started with \(goal.countedBeforeStart) already counted. An even pace spreads the rest from \(start) to \(end).")
            } else {
                Text("An even pace spreads your \(goal.target) books from \(start) to \(end).")
            }
            if today > goal.paceStart, let yesterday {
                Text("Through yesterday, \(yesterday), an even pace had passed \(Int(pace.even)) books. You have finished \(goal.count).")
            } else {
                Text("Your pace starts today. You have finished \(goal.count).")
            }
            Text("On track means within one book of an even pace. Today is yours to read.")
        }
        .font(.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: .rect(cornerRadius: 18))
        .padding(.top, 8)
    }

    private func countedRow(_ book: CountedBook, year: Int) -> some View {
        let libraryBook = library.books.first { $0.fingerprint == book.book }
        let day = GoalWording.date(book.day, calendar: goals.calendar)
        let date = book.uncertain ? "Around \(day) · date uncertain"
            : book.kind == .byHand ? "Marked finished \(day)" : "Finished \(day)"
        let residency = if let libraryBook {
            !libraryBook.isFinished && libraryBook.lastOpenedAt != nil ? "Reading again now" : nil as String?
        } else { "No longer in your library" }
        return bookRow(book.title, fingerprint: book.book, detail: [date, residency].compactMap { $0 }.joined(separator: " · ")) {
            Button(role: .destructive) {
                perform { undo = try goals.takeOff(year: year, book: book.book) }
            } label: {
                Text("Take off").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("goalTakeOff-\(book.title)")
        }
    }

    private func waitingRow(_ candidate: FinishCandidate, year: Int) -> some View {
        let day = GoalWording.date(candidate.day, calendar: goals.calendar)
        let detail = candidate.uncertain
            ? "Finished around \(day) · date uncertain · not counted yet"
            : "Finished \(day) · not counted yet"
        return bookRow(candidate.title, fingerprint: candidate.book, detail: detail) {
            Button {
                perform { try goals.count(candidate, year: year) }
            } label: {
                Text("Count it").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("goalCountIt-\(candidate.title)")
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("Leave out") { perform { try goals.leaveOut(candidate, year: year) } }
                .tint(theme.accent)
        }
        .accessibilityAction(named: Text("Leave out")) { perform { try goals.leaveOut(candidate, year: year) } }
    }

    private func leftOutRow(_ candidate: FinishCandidate, year: Int) -> some View {
        let day = GoalWording.date(candidate.day, calendar: goals.calendar)
        return bookRow(candidate.title, fingerprint: candidate.book,
                       detail: candidate.uncertain ? "Around \(day) · date uncertain" : "Finished \(day)") {
            Button {
                perform {
                    try goals.count(candidate, year: year)
                    // The Undo of its Take off has nothing left to put back.
                    if undo?.book == candidate.book { undo = nil }
                }
            } label: {
                Text("Count it").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("goalCountAgain-\(candidate.title)")
        }
    }

    private func bookRow<Action: View>(_ title: String, fingerprint: String, detail: String,
                                       @ViewBuilder action: () -> Action) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                   : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            GoalBookSwatch(fingerprint: fingerprint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(.headline, design: .serif))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            action().font(.subheadline)
        }
        .padding(.vertical, 5)
    }

    private var syncDescription: String {
        switch syncState {
        case .off: "On this iPhone and in its backup."
        case .synced: "Synced with your Leaf folder in iCloud Drive."
        case .waiting: "Based on this device · Changes waiting to sync"
        }
    }

    @ViewBuilder private var undoBar: some View {
        if let undo {
            HStack {
                Text("Book taken off")
                Spacer()
                Button {
                    perform {
                        try goals.undo(undo)
                        self.undo = nil
                    }
                } label: {
                    Text("Undo").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("goalUndo")
            }
            .font(.subheadline)
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 20)
        }
    }

    private func refresh() {
        goal = goals.summary(year: year, library: library.books)
        earlier = goals.years.filter { $0 < year }.reversed().compactMap { goals.summary(year: $0, library: library.books) }
        today = goals.today
        syncState = goals.syncState
    }

    private func erase() {
        perform {
            guard let goal else { return }
            try goals.erase(year: year)
            visibility.set(false, for: goal)
            dismiss()
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
            refresh()
        } catch {
            mutationError = error.localizedDescription
        }
    }
}

private struct PaceHelpLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(.caption2)
        }
    }
}
