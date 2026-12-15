import SwiftUI

struct PortionHowIReadView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @State private var latinDraft: String?
    @State private var cjkDraft: String?
    @State private var showPace: Bool?

    let defaults: UserDefaults
    let onPaceChange: () -> Void

    private static let paceFormat = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    paceField("English", unit: "Words a minute", id: "portionLatinPace", script: .latin, draft: $latinDraft)
                    paceField("Chinese", unit: "Characters a minute", id: "portionCJKPace", script: .cjk, draft: $cjkDraft)
                }
                .listRowBackground(theme.surface)

                Section {
                    Toggle("Show pace", isOn: Binding(get: { showPace ?? PortionSettings.showsPace(defaults) },
                                                      set: { showPace = $0 }))
                        .accessibilityIdentifier("portionShowPace")
                }
                .listRowBackground(theme.surface)
            }
            .leafFormStyle()
            .navigationTitle("How I read")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: save)
                        .disabled(!valid(latinDraft) || !valid(cjkDraft))
                        .accessibilityIdentifier("portionHowIReadDone")
                }
            }
        }
    }

    private func paceField(_ title: LocalizedStringKey, unit: LocalizedStringKey, id: String,
                           script: PortionScript, draft: Binding<String?>) -> some View {
        LabeledContent {
            TextField(unit, text: Binding(get: { draft.wrappedValue ?? PortionSettings.pace(script, in: defaults).formatted(Self.paceFormat) },
                                          set: { draft.wrappedValue = $0 }))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .accessibilityLabel(script == .latin ? Text("English words a minute") : Text("Chinese characters a minute"))
                .accessibilityIdentifier(id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(unit).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func value(_ draft: String) -> Double? {
        guard let result = try? Self.paceFormat.parseStrategy.parse(draft), result.isFinite else { return nil }
        return result
    }

    private func valid(_ draft: String?) -> Bool {
        draft.map { value($0) != nil } ?? true
    }

    private func save() {
        let latinChanged = latinDraft.flatMap(value).map { PortionSettings.setPace($0, for: .latin, in: defaults) } ?? false
        let cjkChanged = cjkDraft.flatMap(value).map { PortionSettings.setPace($0, for: .cjk, in: defaults) } ?? false
        if let showPace, showPace != PortionSettings.showsPace(defaults) {
            defaults.set(showPace, forKey: PortionSettings.showPaceKey)
        }
        if latinChanged || cjkChanged { onPaceChange() }
        dismiss()
    }
}
