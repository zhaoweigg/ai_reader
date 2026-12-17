import Combine
import SwiftUI

extension EnvironmentValues {
    /// Reading statistics, for the screens: settings, the receipt and the switches. Nil in previews.
    @Entry var readingHistory: (any ReadingHistoryQuerying)? = nil
}

/// Settings › Reading history (RS-2's small screen; RS-4 replaces it and keeps the identifiers):
/// the switch with the running receipt, Clear reading history, and where the history lives.
struct ReadingHistorySettingsView: View {
    @Environment(\.readingHistory) private var history
    /// Bumped when the history changes, so the receipt and the switch follow it.
    @State private var revision = 0
    @State private var confirmingClear = false
    @State private var clearFailed = false

    var body: some View {
        Form {
            if let history {
                let _ = revision
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Keep reading history", isOn: Binding(get: { history.settings.enabled }, set: { history.setEnabled($0) }))
                            .disabled(!history.isAvailable)
                            .accessibilityIdentifier("historyEnabled")
                        Text(receiptLine(history)).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("historyReceipt")
                    }
                } footer: {
                    if !history.isAvailable {
                        Text("Reading history can't be read right now. Unlock \(ReadingHistoryWording.device) and open this again; nothing is recorded until then.")
                    }
                }
                Section {
                    Button("Clear reading history…", role: .destructive) { confirmingClear = true }
                        .disabled(!history.isAvailable)
                        .accessibilityIdentifier("historyClear")
                } footer: {
                    Text("On \(ReadingHistoryWording.device) and in its backup. Not synced. It holds no places and no text from your books or your questions, and Ask Leaf cannot read it.")
                }
            }
        }
        .navigationTitle("Reading history")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(history?.changes ?? Empty().eraseToAnyPublisher()) { revision += 1 }
        .confirmationDialog("Clear reading history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear reading history", role: .destructive) {
                do { try history?.clearAll() } catch { clearFailed = true }
            }.accessibilityIdentifier("confirmHistoryClear")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every minute, finish and Ask Leaf count recorded on \(ReadingHistoryWording.device) is deleted. Your books, places and highlights stay.")
        }
        .alert("Reading history could not be cleared", isPresented: $clearFailed) {
            Button("OK", role: .cancel) {}
        } message: { Text("Try again in a moment.") }
    }

    private func receiptLine(_ history: any ReadingHistoryQuerying) -> String {
        guard history.isAvailable else { return "Unavailable" }
        guard history.settings.enabled || history.settings.since != nil else { return "Off" }
        let line = ReadingHistoryWording.receipt(history.receipt(rule: HistoryRule()), calendar: history.calendar)
        if !history.settings.enabled { return "Off · " + line }
        return history.settings.paused ? "Paused · " + line : line
    }
}
