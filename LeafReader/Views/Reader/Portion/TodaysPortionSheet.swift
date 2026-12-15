import SwiftUI

/// The sheet Today's portion: how much to read today, a preview of where that stops, and
/// Mark my stop. A medium-height panel over the page; the book behind does not move, and
/// Cancel changes nothing.
///
/// One view per section, so later parts each add a file and a line at a marked place:
/// - TP-5: the Finish by tab and the plan section (`Tab`, `PortionTodaySection`).
/// - TP-9: the Listen rows.
struct TodaysPortionSheet: View {
    @Environment(\.leafTheme) private var theme
    let source: PortionSource
    @ObservedObject var portion: ReaderPortion
    let syncStatus: PortionSyncStatus
    let feedback: PortionFeedback
    /// "Based on 200 words a minute", for the text the preview counted.
    let paceNote: () -> String
    var initialAmount: PortionAmount?
    /// While Listen plays: the playback speed the listening estimate is at, such as "1×".
    var listenSpeed: String?
    let onDone: () -> Void

    enum Tab: Hashable { case amount, finishBy }
    @State private var tab: Tab = .amount
    @State private var minutes = 10
    @State private var finishBy = PortionClock.today.adding(days: 6)
    @State private var otherText = ""
    @State private var choosingOther = false
    @State private var start: PortionStartKind = .screen
    @State private var phase: PreviewPhase = .loading
    @State private var markError: String?
    @State private var confirmingReplace = false
    @State private var initialized = false
    @State private var question: PortionFeedback.Question?
    @State private var showingHowIRead = false
    /// Listen will pause at a stop set while listening; the reader can turn it off before marking.
    @State private var listenPauses = true
    @State private var marking = false
    /// The reader chose the longer end offered when no whole sentence fitted.
    @State private var choseLonger = false
    @FocusState private var otherFocused: Bool

    enum PreviewPhase: Equatable { case loading, ready(PortionPreview), failed(String) }
    private struct Request: Equatable { var amount: PortionAmount?; var start: PortionStartKind; var other: Bool; var attempt: Int }

    private var amount: PortionAmount? {
        switch tab {
        case .amount:
            let value = choosingOther ? Int(otherText.trimmingCharacters(in: .whitespaces)) : minutes
            guard let value, value > 0 else { return nil }
            if source.portionUnit == .pages { return .pages(value) }
            return value <= 180 ? .minutes(value) : nil
        case .finishBy:
            return .finishBy(finishBy)
        }
    }
    private var datePlan: PortionDayPlanner? { portion.datePlan?.isDatePlan == true ? portion.datePlan : nil }
    private var datePassed: Bool { datePlan?.status(showsPace: false)?.hasPassed == true }
    private var request: Request { Request(amount: amount, start: start, other: choosingOther, attempt: attempts) }
    private var preview: PortionPreview? { if case .ready(let preview) = phase { return preview } else { return nil } }
    /// The preview Mark my stop would save: not one where no whole sentence fits, until its longer end is chosen.
    private var markable: PortionPreview? { preview?.longer == nil ? preview : nil }
    /// A stop already marked for today that a new one would replace.
    private var current: TodaysPortion? { portion.markedFor == nil ? portion.portion : nil }
    private var continues: Bool { current?.passedAt != nil }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let question {
                        PortionFeedbackRow(question: question, onAnswer: answer)
                    }
                    if let datePlan {
                        PortionPlanSection(planner: datePlan, todaysStop: current, unmatched: portion.unmatched,
                                           showsPace: PortionSettings.showsPace(ReaderModel.portionDefaults), onEnd: { endPlan() },
                                           onChanged: onDone)
                        if !datePassed {
                            Text("Just for today").font(.subheadline.weight(.semibold)).accessibilityIdentifier("portionJustForToday")
                        }
                    } else if let current, !continues {
                        PortionTodaySection(portion: current, unmatched: portion.unmatched) { endPlan() }
                    }
                    // With a date plan set, the chosen amount is Just for today.
                    if datePlan == nil {
                        Picker("Amount", selection: $tab) {
                            Text(source.portionUnit == .pages ? "Pages" : "Minutes").tag(Tab.amount)
                            Text("Finish by").tag(Tab.finishBy)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("portionTab")
                    }
                    if !datePassed, source.portionStarts.count > 1 {
                        PortionStartSection(starts: source.portionStarts, start: $start)
                    }
                    if !datePassed {
                        switch tab {
                        case .amount:
                            PortionMinutesSection(minutes: $minutes, otherText: $otherText, choosingOther: $choosingOther,
                                                  otherFocused: $otherFocused, unit: source.portionUnit)
                            PortionPreviewCard(phase: phase, invalidAmount: amount == nil, todaysStop: current?.stop, listenSpeed: listenSpeed,
                                               onLonger: { choseLonger = true; phase = .ready($0) }) { reload() }
                            PortionEstimateFooter(preview: markable,
                                                  paceNote: markable.flatMap { $0.aboutMinutes == nil ? nil : $0.startKind == .spoken ? PortionListenSection.paceNote : paceNote() },
                                                  onHowIRead: source.portionUnit == .minutes ? { showingHowIRead = true } : nil)
                            if let markable, markable.startKind == .spoken {
                                PortionListenSection(pauses: $listenPauses, pageStop: source.portionUnit == .pages)
                            }
                            if let finishBy = datePlan?.status(showsPace: false)?.finishBy {
                                Text(PortionDatePlan.justForTodayNote(finishBy))
                                    .font(.footnote).foregroundStyle(theme.foreground.opacity(0.75))
                                    .accessibilityIdentifier("portionJustForTodayNote")
                            }
                        case .finishBy:
                            PortionFinishBySection(day: $finishBy, today: PortionClock.today)
                            PortionFinishByPreview(phase: phase) { reload() }
                            Text("Stays set until you finish, change the date or end the plan.")
                                .font(.footnote).foregroundStyle(theme.foreground.opacity(0.75))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("portionFinishByNote")
                        }
                    }
                    PortionSyncLine(status: syncStatus)
                    if let markError {
                        Text(markError).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("portionMarkError")
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            if !datePassed { markButton }
        }
        .background(theme.canvas)
        .navigationTitle("Today's portion")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onDone).accessibilityIdentifier("portionCancel")
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            let initial: Int
            switch initialAmount {
            case .pages(let pages): initial = pages
            case .minutes(let minutes): initial = minutes
            default: initial = source.portionUnit == .pages ? 5 : 10
            }
            if PortionMinutesSection.choices.contains(initial) { minutes = initial }
            else { choosingOther = true; otherText = String(initial) }
            if let first = source.portionStarts.first { start = first }
            if source.portionUnit == .minutes, start != .spoken {
                question = feedback.takeQuestionForNextPortion()
            }
        }
        .sheet(isPresented: $showingHowIRead) {
            PortionHowIReadView(defaults: feedback.defaults, onPaceChange: reload)
        }
        .task(id: request) { await load(debounce: request.other) }
        .confirmationDialog("Replace today's stop?", isPresented: $confirmingReplace, titleVisibility: .visible) {
            Button("Mark the new stop") { mark(basis: markBasis) }.accessibilityIdentifier("portionConfirmReplace")
            Button("Keep today's stop", role: .cancel) {}
        } message: {
            if let current {
                let location = PDFPortionPages.pageNumber(current.stop).map { "the end of page \($0)" }
                    ?? "about \(ReadingStatus.wholePercent(current.stop.progress))%"
                Text("Today's stop at \(location) goes, and the new one takes its place.")
            }
        }
    }

    private var markButton: some View {
        Button {
            if current == nil || markBasis == .another { mark(basis: markBasis) } else { confirmingReplace = true }
        } label: {
            Text("Mark my stop")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(theme.onAccent)
                .background(theme.accent.opacity(markable == nil || marking ? 0.4 : 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(markable == nil || marking)
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
        .background(theme.canvas)
        .accessibilityIdentifier("portionMark")
    }

    // MARK: Actions

    @State private var attempts = 0
    private func reload() {
        phase = .loading
        attempts += 1
    }

    private func answer(_ response: PortionFeedback.Response) {
        guard let shownQuestion = question else { return }
        question = nil
        if feedback.answer(response, to: shownQuestion) { reload() }
    }

    private func load(debounce: Bool) async {
        guard !datePassed else { return }
        guard let amount else {
            phase = .failed(source.portionUnit == .pages ? PDFPortionError.invalidAmount.localizedDescription : PortionError.invalidMinutes.localizedDescription)
            return
        }
        if debounce { try? await Task.sleep(for: .milliseconds(350)) }
        guard !Task.isCancelled else { return }
        phase = .loading
        choseLonger = false
        do {
            let value = try await source.previewPortion(amount, from: start)
            guard !Task.isCancelled else { return }
            phase = .ready(value)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private var markBasis: TodaysPortion.Basis {
        if tab == .finishBy { return .plan }
        if continues { return .another }
        return datePlan == nil ? .plan : .justForToday
    }

    private func mark(basis: TodaysPortion.Basis) {
        guard let preview = markable else { return }
        guard preview.startKind == .spoken, let amount else { save(preview, basis: basis); return }
        // Narration may have moved on while the sheet was open: work the preview out again first.
        marking = true
        Task {
            defer { marking = false }
            do {
                let fresh = try await source.previewPortion(amount, from: .spoken)
                guard fresh.from != preview.from else { save(preview, basis: basis); return }
                if let longer = fresh.longer {
                    // No whole sentence fits from here: the longer end only if the reader chose one.
                    if choseLonger { save(longer, basis: basis) } else { phase = .ready(fresh) }
                    return
                }
                save(fresh, basis: basis)
            } catch is CancellationError {
            } catch { markError = error.localizedDescription }
        }
    }

    private func save(_ preview: PortionPreview, basis: TodaysPortion.Basis) {
        do {
            try source.markPortion(preview, basis: basis, listenPauses: preview.startKind == .spoken && tab == .amount ? listenPauses : nil)
            onDone()
        } catch { markError = error.localizedDescription }
    }

    private func endPlan() {
        do { try portion.endPlan(); onDone() } catch { markError = error.localizedDescription }
    }
}

// MARK: Sections

/// Today's stop as marked, with End plan. TP-5 adds a date plan's numbers here.
struct PortionTodaySection: View {
    @Environment(\.leafTheme) private var theme
    let portion: TodaysPortion
    let unmatched: Bool
    let onEnd: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today's stop").font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(theme.foreground.opacity(0.65))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("portionToday")
            Spacer(minLength: 8)
            Button("End plan", role: .destructive, action: onEnd)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("portionEndPlan")
        }
        .padding(14)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var detail: String {
        if unmatched { return "Couldn't be placed in this copy" }
        if portion.toEnd { return "To the end of the book" }
        if let page = PDFPortionPages.pageNumber(portion.stop) { return "Through page \(page)" }
        var text = "To about \(ReadingStatus.wholePercent(portion.stop.progress))%"
        if case .minutes(let minutes) = portion.amount { text = "\(minutes) min · " + text }
        return text
    }
}

/// While a way back shows: start from the reading place, or from the screen.
struct PortionStartSection: View {
    let starts: [PortionStartKind]
    @Binding var start: PortionStartKind

    var body: some View {
        Picker("Start from", selection: $start) {
            ForEach(starts, id: \.self) { kind in Text(Self.title(kind)).tag(kind) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("portionStart")
    }

    static func title(_ kind: PortionStartKind) -> String {
        switch kind {
        case .readingPlace: return "Your reading place"
        case .screen: return "Start here"
        case .spoken: return "What's being read"
        }
    }
}

/// 5, 10, 15, 30 or Other minutes. Ten is suggested.
struct PortionMinutesSection: View {
    @Environment(\.leafTheme) private var theme
    @Binding var minutes: Int
    @Binding var otherText: String
    @Binding var choosingOther: Bool
    var otherFocused: FocusState<Bool>.Binding
    var unit: PortionUnit = .minutes
    static let choices = [5, 10, 15, 30]
    private var inputTitle: String { unit == .pages ? "Pages" : "Minutes" }
    private var identifier: String { unit == .pages ? "portionPages" : "portionMinutes" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(Self.choices, id: \.self) { value in
                    chip(String(value), selected: !choosingOther && minutes == value, id: "\(identifier)-\(value)",
                         label: "\(value) \(inputTitle.lowercased())") {
                        choosingOther = false; minutes = value; otherFocused.wrappedValue = false
                    }
                }
                chip("Other", selected: choosingOther, id: "\(identifier)Other", label: "Other") {
                    choosingOther = true
                    if otherText.isEmpty { otherText = String(minutes) }
                    otherFocused.wrappedValue = true
                }
            }
            if choosingOther {
                HStack(spacing: 8) {
                    TextField(inputTitle, text: $otherText)
                        .keyboardType(.numberPad)
                        .focused(otherFocused)
                        .font(.body.monospacedDigit())
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(theme.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: 120)
                        .accessibilityLabel(inputTitle)
                        .accessibilityIdentifier(unit == .pages ? "portionOtherPages" : "portionOtherMinutes")
                    Text(unit == .pages ? "pages" : "min · 1 to 180").font(.footnote).foregroundStyle(theme.foreground.opacity(0.65))
                }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, id: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(selected ? .semibold : .regular))
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? theme.onAccent : theme.foreground)
                .background(selected ? theme.accent : theme.foreground.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// "About 10 min", from and to, before anything is marked. No text from further on.
struct PortionPreviewCard: View {
    @Environment(\.leafTheme) private var theme
    let phase: TodaysPortionSheet.PreviewPhase
    let invalidAmount: Bool
    /// The stop already marked today, so "From" can name it when a new portion starts there.
    let todaysStop: PortionPlace?
    /// While Listen plays: the speed a listening estimate is at.
    var listenSpeed: String?
    /// No whole sentence fits: the reader takes the longer end offered.
    var onLonger: (PortionPreview) -> Void = { _ in }
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .loading:
                HStack(spacing: 10) { ProgressView(); Text("Finding a good place to stop…").font(.subheadline) }
                    .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
                    .accessibilityIdentifier("portionPreviewLoading")
            case .failed(let message):
                Text(message).font(.subheadline).accessibilityIdentifier("portionPreviewError")
                if !invalidAmount {
                    Button("Try again", action: onRetry).font(.subheadline.weight(.semibold)).accessibilityIdentifier("portionPreviewRetry")
                }
            case .ready(let preview):
                if let longer = preview.longer {
                    PortionLongerEnd(preview: preview, longer: longer) { onLonger(longer) }
                } else {
                    Text(heading(preview))
                        .font(.system(.title, design: .serif))
                        .accessibilityIdentifier("portionPreviewMinutes")
                    row("From", from(preview), id: "portionPreviewFrom")
                    Divider().overlay(theme.foreground.opacity(0.12))
                    row("To", destination(preview), id: "portionPreviewTo")
                    if preview.startKind == .spoken, preview.aboutMinutes != nil, let listenSpeed {
                        Divider().overlay(theme.foreground.opacity(0.12))
                        row("At", "\(listenSpeed) speed", id: "portionPreviewSpeed")
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func from(_ preview: PortionPreview) -> String {
        let place = PDFLocator.pageIndex(preview.from.locator).map { "page \($0 + 1)" } ?? "\(ReadingStatus.wholePercent(preview.from.progress))%"
        if preview.from == todaysStop { return "today's stop · \(place)" }
        switch preview.startKind {
        case .screen: return "where you are · \(place)"
        case .readingPlace: return "your reading place · \(place)"
        case .spoken: return PDFLocator.pageIndex(preview.from.locator) == nil ? "the sentence being read · \(place)" : "the page being read · \(place)"
        }
    }

    private func heading(_ preview: PortionPreview) -> String {
        if let start = PDFLocator.pageIndex(preview.from.locator), let stop = PDFLocator.pageIndex(preview.stop.locator) {
            let pages = stop - start + 1
            return pages == 1 ? "1 page" : "\(pages) pages"
        }
        guard let about = preview.aboutMinutes else { return "Today's portion" }
        return preview.startKind == .spoken ? "About \(about) min of listening" : "About \(about) min"
    }

    private func destination(_ preview: PortionPreview) -> String {
        if preview.toEnd { return "the end of the book" }
        if let page = PDFLocator.pageIndex(preview.stop.locator) { return "page \(page + 1)" }
        return "about \(ReadingStatus.wholePercent(preview.stop.progress))%"
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(theme.foreground.opacity(0.75))
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.body)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// What the stop comes to, what the estimate is based on, and how to change it.
struct PortionEstimateFooter: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    let preview: PortionPreview?
    let paceNote: String?
    let onHowIRead: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let preview {
                Text("Stops at \(preview.endsAt). For today only. Keep reading if you like.")
                    .accessibilityIdentifier("portionPreviewNote")
            }
            if let onHowIRead {
                let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                layout {
                    if let paceNote {
                        Text(paceNote).accessibilityIdentifier("portionPaceNote")
                    }
                    Button(action: onHowIRead) {
                        Text("How I read")
                            .fontWeight(.semibold)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("portionHowIRead")
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(theme.foreground.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Where the portion is kept: "Syncs with your Leaf folder in iCloud Drive", "Changes
/// waiting to sync" or "On this iPhone".
struct PortionSyncLine: View {
    @Environment(\.leafTheme) private var theme
    let status: PortionSyncStatus

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.footnote)
            .foregroundStyle(theme.foreground.opacity(0.6))
            .accessibilityIdentifier("portionSyncStatus")
    }

    private var text: String {
        switch status {
        case .connected: return "Syncs with your Leaf folder in iCloud Drive"
        case .waiting: return "Changes waiting to sync"
        case .local: return UIDevice.current.userInterfaceIdiom == .pad ? "On this iPad" : "On this iPhone"
        }
    }
    private var symbol: String {
        switch status {
        case .connected: return "icloud"
        case .waiting: return "arrow.triangle.2.circlepath.icloud"
        case .local: return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        }
    }
}
