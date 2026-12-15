import PDFKit
import SwiftUI

struct PortionAboutSection: View {
    let record: PortionRecord
    let plan: PortionPlan
    let finishBy: PortionDay
    let isPDF: Bool
    let localFile: URL?
    let onDownload: () -> Void

    @EnvironmentObject private var portions: ReadingPortionStore
    @EnvironmentObject private var sync: ICloudSync
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(PortionSettings.showPaceKey) private var showsPace = true
    @State private var pageCount: Int?
    @State private var editing: DateEdit?
    @State private var confirmsEnd = false
    @State private var failure: String?

    var body: some View {
        let today = PortionClock.today
        let daysLeft = PortionShare.daysLeft(today: today, finishBy: finishBy)
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 10) {
                row("Finish by", value: finishByLabel(today: today), id: "aboutPortionDate")
                if localFile != nil {
                    Divider()
                    row("Today", value: todayLabel(today, daysLeft: daysLeft), id: "aboutPortionToday")
                    Divider()
                    row("Left", value: daysLeft == 1 ? String(localized: "1 day") : String(localized: "\(daysLeft) days"),
                        id: "aboutPortionLeft")
                }
            }
            .padding(16)
            .background(theme.surface, in: .rect(cornerRadius: 16))

            let actions = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            actions {
                if localFile != nil {
                    Button("Change date") { editing = DateEdit(plan: plan, day: finishBy) }
                        .accessibilityIdentifier("aboutPortionChangeDate")
                } else {
                    Button("Download", action: onDownload)
                        .accessibilityIdentifier("aboutPortionDownload")
                }
                Button("End plan", role: .destructive) { confirmsEnd = true }
                    .accessibilityIdentifier("aboutPortionEndPlan")
            }
            .buttonStyle(.bordered)

            if localFile != nil {
                Text(syncLabel).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("aboutPortionSync")
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $editing) { edit in
            PortionDateEditor(initial: edit.day) { day in changeDate(to: day, editing: edit) }
        }
        .alert("End plan?", isPresented: $confirmsEnd, presenting: plan.id) { id in
            Button("Cancel", role: .cancel) {}
            Button("End plan", role: .destructive) { endPlan(id) }
        }
        .task(id: localFile) {
            guard isPDF, let localFile else { return }
            let count = await Task.detached(priority: .utility) { PDFDocument(url: localFile)?.pageCount }.value
            if !Task.isCancelled { pageCount = count }
        }
    }

    private func row(_ label: LocalizedStringKey, value: String, id: String) -> some View {
        let stacks = typeSize.isAccessibilitySize
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            Text(label).foregroundStyle(.secondary)
            if !stacks { Spacer(minLength: 0) }
            Text(value).multilineTextAlignment(stacks ? .leading : .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func finishByLabel(today: PortionDay) -> String {
        guard localFile != nil, showsPace, today <= finishBy, let pace = pace(today: today) else { return finishBy.shortLabel }
        let paceLabel: String
        switch pace {
        case .ahead: paceLabel = String(localized: "Ahead")
        case .onTrack: paceLabel = String(localized: "On track")
        case .behind: paceLabel = String(localized: "Behind")
        }
        return String(localized: "\(finishBy.shortLabel) · \(paceLabel)")
    }

    private func todayLabel(_ today: PortionDay, daysLeft: Int) -> String {
        if daysLeft == 0 { return String(localized: "The date has passed") }
        return record.libraryStopLabel(for: plan, on: today) ?? String(localized: "Worked out when you open the book")
    }

    private var syncLabel: String {
        switch sync.portionSyncStatus {
        case .connected: String(localized: "Syncs with your Leaf folder in iCloud Drive")
        case .waiting: String(localized: "Changes waiting to sync")
        case .local: String(localized: "On this iPhone")
        }
    }

    private func pace(today: PortionDay) -> PaceWord? {
        let leftAtStart: Double
        let readSinceStart: Double
        // A stop set for the day keeps the starting place for the through-yesterday comparison.
        // Another portion starts after reading today, so it cannot supply that baseline.
        let portion = record.savedDatePortion(for: plan, on: today)
        let baseline = portion?.basis == .another ? nil : portion?.from
        let reached = baseline ?? record.reached ?? plan.start
        if isPDF {
            guard let pageCount, let start = PDFLocator.pageIndex(plan.start.locator),
                  let current = PDFLocator.pageIndex(reached.locator) else { return nil }
            leftAtStart = Double(pageCount - start)
            readSinceStart = Double(current - start)
        } else {
            leftAtStart = 1 - plan.start.progress
            readSinceStart = reached.progress - plan.start.progress
        }
        return PortionShare.pace(leftAtStart: leftAtStart, readSinceStart: readSinceStart,
                                 planDays: PortionShare.planDays(startDay: plan.startDay, finishBy: finishBy),
                                 daysElapsed: PortionShare.daysElapsed(startDay: plan.startDay, today: today))
    }

    private func changeDate(to day: PortionDay, editing edit: DateEdit) {
        guard day != edit.day else { return }
        guard portions.plan(record.fingerprint) == edit.plan else {
            failure = String(localized: "The plan changed while you were editing. Open Change date to try again.")
            return
        }
        do {
            try portions.changeFinishDate(record.fingerprint, to: day)
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func endPlan(_ id: UUID) {
        guard portions.plan(record.fingerprint)?.id == id else { return }
        do { try portions.endPlan(record.fingerprint) }
        catch { failure = error.localizedDescription }
    }

    private struct DateEdit: Identifiable {
        var id: UUID { plan.id }
        let plan: PortionPlan
        let day: PortionDay
    }
}

private struct PortionDateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @State private var selection: Date
    private let today = PortionClock.today
    let onSave: (PortionDay) -> Void

    init(initial: PortionDay, onSave: @escaping (PortionDay) -> Void) {
        self.onSave = onSave
        _selection = State(initialValue: max(initial, PortionClock.today).noon)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker("Finish by", selection: $selection, in: today.noon..., displayedComponents: .date)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .accessibilityIdentifier("aboutPortionDatePicker")
                    .frame(maxWidth: .infinity)
            }
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle("Change date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(PortionDay(selection, in: Self.calendar.timeZone))
                        dismiss()
                    }
                    .accessibilityIdentifier("aboutPortionSaveDate")
                }
            }
        }
        .environment(\.calendar, Self.calendar)
        .environment(\.timeZone, Self.calendar.timeZone)
        .presentationDetents([.medium, .large])
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}

extension PortionRecord {
    fileprivate func savedDatePortion(for plan: PortionPlan, on day: PortionDay) -> TodaysPortion? {
        guard case .finishBy(let date) = plan.amount, day <= date,
              let today, today.day == day, today.planID == plan.id, today.planRevision == plan.revision else { return nil }
        return today
    }

    /// A Library caption uses the already stored stop for this day and revision.
    func libraryStopLabel(for plan: PortionPlan, on day: PortionDay) -> String? {
        guard let today = savedDatePortion(for: plan, on: day) else { return nil }
        if case .minutes = today.amount { return nil }
        if today.passedAt != nil { return String(localized: "Past today's stop") }
        if let page = PDFLocator.pageIndex(today.stop.locator), page < Int.max {
            return String(localized: "Through p. \(page + 1)")
        }
        return String(localized: "To \(today.stop.progress.formatted(.percent.precision(.fractionLength(0))))")
    }
}
