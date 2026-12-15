import SwiftUI

/// A date plan once set: the date and how it is going, the plain numbers, today's stop,
/// Change date and End plan. Once the date has passed: the count left, Choose a new date
/// and End plan, with no pace word.
struct PortionPlanSection: View {
    @Environment(\.leafTheme) private var theme
    @ObservedObject var planner: PortionDayPlanner
    /// Today's stop as this sitting shows it, nil when none is for today here.
    let todaysStop: TodaysPortion?
    let unmatched: Bool
    let showsPace: Bool
    let onEnd: () -> Void
    /// Called after the date changed, so the sheet can close.
    let onChanged: () -> Void

    @State private var choosingDate = false
    @State private var newDate = PortionClock.today
    @State private var confirmingChange = false
    @State private var changeError: String?

    var body: some View {
        if let status = planner.status(showsPace: showsPace) {
            VStack(alignment: .leading, spacing: 12) {
                if status.hasPassed { passed(status) } else { current(status) }
                if choosingDate { dateChooser(status) }
                if let changeError {
                    Text(changeError).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("portionChangeDateError")
                }
            }
            .confirmationDialog("Replace today's stop?", isPresented: $confirmingChange, titleVisibility: .visible) {
                Button("Change the date") { change() }.accessibilityIdentifier("portionConfirmChangeDate")
                Button("Keep today's stop", role: .cancel) {}
            } message: {
                Text("Finish by \(newDate.shortLabel). Today's stop is worked out again from where you are.")
            }
        }
    }

    // MARK: States

    private func current(_ status: PortionPlanStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Finish by").foregroundStyle(theme.foreground.opacity(0.75))
                Spacer(minLength: 12)
                Text(status.pace.map { "\(status.finishBy.weekdayLabel) · \(PortionFinishByWords.pace($0))" } ?? status.finishBy.weekdayLabel)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("portionPlanFinishBy")
            Text(status.numbers)
                .font(.footnote).foregroundStyle(theme.foreground.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("portionPlanNumbers")
            Divider().overlay(theme.foreground.opacity(0.12))
            todayRow
            HStack(spacing: 12) {
                Button("Change date") { newDate = status.finishBy; choosingDate.toggle() }
                    .accessibilityIdentifier("portionChangeDate")
                Spacer(minLength: 8)
                Button("End plan", role: .destructive, action: onEnd).accessibilityIdentifier("portionEndPlan")
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var todayRow: some View {
        switch planner.phase {
        case .placing:
            HStack(spacing: 10) {
                ProgressView()
                Text("Working out today's share…").font(.subheadline)
                Spacer(minLength: 8)
                Button("Cancel") { planner.cancel() }.font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).accessibilityIdentifier("portionPlanCancelWalk")
            }
            .accessibilityIdentifier("portionPlanPlacing")
        case .unmatched, .cancelled:
            HStack(spacing: 10) {
                Text(planner.phase == .unmatched ? "Today's share couldn't be placed in this copy" : "Today's share isn't worked out yet")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Button(planner.phase == .unmatched ? "Retry" : "Work it out") { Task { await planner.place() } }
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).accessibilityIdentifier("portionPlanRetry")
            }
        case .idle, .datePassed:
            HStack(alignment: .firstTextBaseline) {
                Text("Today's stop").foregroundStyle(theme.foreground.opacity(0.75))
                Spacer(minLength: 12)
                Text(todayDetail).multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("portionToday")
        }
    }

    private var todayDetail: String {
        guard let todaysStop else { return "Not set" }
        if unmatched { return "Couldn't be placed in this copy" }
        if todaysStop.passedAt != nil { return "Read" }
        if let page = PDFPortionPages.pageNumber(todaysStop.stop) {
            return todaysStop.toEnd ? "To the end of the book" : "Through page \(page)"
        }
        var text = todaysStop.toEnd ? "To the end of the book" : "To about \(ReadingStatus.wholePercent(todaysStop.stop.progress))%"
        if case .minutes(let minutes) = todaysStop.amount { text = "\(minutes) min · " + text }
        return text
    }

    private func passed(_ status: PortionPlanStatus) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("The date has passed").font(.system(.title, design: .serif)).accessibilityIdentifier("portionDatePassed")
                row("You planned", status.finishBy.weekdayLabel, id: "portionPlanned")
                Divider().overlay(theme.foreground.opacity(0.12))
                row("Left", status.leftLabel, id: "portionLeft")
            }
            .padding(16)
            .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Button { newDate = PortionClock.today.adding(days: 6); choosingDate = true } label: {
                Text("Choose a new date").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(theme.onAccent)
                    .background(theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("portionChooseNewDate")
            Button(role: .destructive, action: onEnd) {
                Text("End plan").frame(maxWidth: .infinity, minHeight: 50)
                    .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .accessibilityIdentifier("portionEndPlan")
        }
    }

    private func dateChooser(_ status: PortionPlanStatus) -> some View {
        HStack(spacing: 12) {
            PortionDayPicker(day: $newDate, from: PortionClock.today, label: "New date")
            Spacer(minLength: 8)
            Button("Save") {
                if planner.replacingNeedsConfirmation { confirmingChange = true } else { change() }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            .disabled(newDate == status.finishBy && !status.hasPassed)
            .accessibilityIdentifier("portionSaveDate")
        }
        .padding(.horizontal, 14).frame(minHeight: 50)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func change() {
        Task {
            do {
                try await planner.changeDate(to: newDate)
                choosingDate = false
                onChanged()
            } catch { changeError = error.localizedDescription }
        }
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(theme.foreground.opacity(0.75))
            Spacer(minLength: 12)
            Text(value)
        }
        .font(.body)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}
