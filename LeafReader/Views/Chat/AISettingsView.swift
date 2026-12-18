import SwiftUI

struct AISettingsView: View {
    @Environment(\.leafTheme) private var theme
    @EnvironmentObject private var settings: AISettingsStore
    @State private var configuration = ChatConfiguration()
    @State private var replacementKey = ""
    @State private var hasKey = false
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        Form {
            Group {
                Section {
                    Picker("Provider", selection: $configuration.provider) {
                        ForEach(ChatProviderKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }.accessibilityIdentifier("aiProvider")
                    if configuration.provider != .chatGPT {
                        TextField("Model ID", text: $configuration.profile.model)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("aiModel")
                        if configuration.provider == .anthropic {
                            Menu {
                                Button("Haiku 5.5") { configuration.profile.model = "claude-haiku-5-5" }
                                Button("Haiku 4.5") { configuration.profile.model = "claude-haiku-4-5" }
                            } label: {
                                // Fill the row: on iOS 27 a Form menu row only opens from its
                                // text, so a tap on the row's empty side did nothing.
                                Text("Choose a Haiku model").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                        }
                        TextField("Full HTTPS endpoint", text: $configuration.profile.endpoint, axis: .vertical)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("aiEndpoint")
                    }
                } header: { Text("Model connection") } footer: {
                    if configuration.provider == .chatGPT {
                        Text("Connect your ChatGPT account and choose a model available to your plan. No API key is needed.")
                    } else {
                        Text("Change the model ID without changing the reader. For another service, choose its API format and full endpoint. Each destination has its own saved key.")
                    }
                }
                if configuration.provider == .chatGPT {
                    ChatGPTConnectionView(accounts: settings.chatGPT, model: $configuration.profile.model)
                } else {
                    Section {
                        SecureField(hasKey ? "Replace saved key (optional)" : "Enter API key", text: $replacementKey)
                            .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("aiAPIKey")
                        if hasKey {
                            Label("Key saved in Keychain", systemImage: "lock.fill").font(.footnote)
                            Button("Remove saved key", role: .destructive) {
                                do { try settings.removeKey(for: configuration); refreshKey() }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    } header: { Text("API key") } footer: { Text("Your own provider key is stored on this device. API usage is billed by your provider. No key is bundled with Leaf.") }
                }
                ModelResponseControls(configuration: $configuration, accounts: settings.chatGPT, apiKey: {
                    try? settings.key(for: configuration)
                })
                AgentLimitsSection(configuration: $configuration)
                Section("Reading context") {
                    Toggle("Include current passage", isOn: $configuration.sharePage).accessibilityIdentifier("aiSharePage")
                    if configuration.sharePage {
                        contextStepper("Passage and nearby text", value: $configuration.contextLimits.characters, range: ReadingContextLimits.characterRange, step: 1000, id: "contextCharacters")
                        contextStepper("Text before", value: $configuration.contextLimits.before, range: ReadingContextLimits.beforeRange, step: 400, id: "contextBefore")
                        contextStepper("Text after", value: $configuration.contextLimits.after, range: ReadingContextLimits.afterRange, step: 400, id: "contextAfter")
                    }
                    let limit = configuration.contextLimits.characters.formatted()
                    Text("With passage sharing on, sending can include your question, up to \(limit) characters of selected or visible text and nearby text, book details, reading progress and recent discussion. Leaf prepares excerpts on this device. Enabled tools can search book text up to where you stopped reading and read highlight and note text. Turning sharing off withholds passages and the text of highlights and notes and disables book text search. Enabled tools can still send titles, authors, progress and saved-item details such as chapter, date and position. Catalog and bestseller lists are available to every chat.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if configuration.sharePage {
                        Text("Nearby text stays within the current chapter, and text after a selection stops at the end of the visible page. Larger limits give the AI more to work with but use more of your plan.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("Book and General chat messages are saved here until you clear them. With iCloud sync on, messages and their deletions sync to your other devices. Drafts and picture files stay on this device. Provider retention follows that provider’s policy.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink { QuickPromptsEditor(closes: false) } label: {
                        HStack {
                            Text("Quick prompts")
                            Spacer()
                            Text(settings.quickPrompts.map(\.label).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.accessibilityIdentifier("openQuickPrompts")
                } footer: { Text("The buttons Ask Leaf shows for selected text. Changes to them are saved as you make them.") }
                if configuration.provider != .chatGPT {
                    Section("Response length") {
                        Stepper("Maximum output: \(configuration.profile.maxOutputTokens) tokens", value: $configuration.profile.maxOutputTokens, in: 256...8192, step: 256)
                        if configuration.provider == .chatCompletions {
                            Toggle("Use legacy max_tokens field", isOn: $configuration.profile.legacyTokenLimit)
                        }
                    }
                }
                AgentTroubleshootingSection(configuration: $configuration)
                if let error { Section { Text(error).foregroundStyle(.red).accessibilityIdentifier("aiSettingsError") } }
                if saved { Section { Label("AI settings saved", systemImage: "checkmark.circle").foregroundStyle(theme.accent) } }
                Section {
                    Button("Save AI settings", action: save).accessibilityIdentifier("saveAISettings")
                } footer: {
                    Text("With iCloud sync on, the last saved AI configuration replaces the earlier set, including passage sharing and trace recording. Quick prompts and dictation language sync separately. Keys, sign-ins and trace files stay on this device.")
                }
            }.listRowBackground(theme.surface)
        }.leafFormStyle()
        .toolbarBackground(theme.canvas, for: .navigationBar)
        .navigationTitle("AI settings").navigationBarTitleDisplayMode(.inline)
        .guideHelp(.ai)
        .onAppear { configuration = settings.configuration; refreshKey() }
        // Settings synced from another device replace what is shown, unless the reader has unsaved changes here.
        .onChange(of: settings.configuration) { old, new in if configuration == old { configuration = new; refreshKey() } }
        .onChange(of: configuration.provider) { _, _ in replacementKey = ""; saved = false; refreshKey() }
        .onChange(of: configuration.profile.endpoint) { _, _ in saved = false; refreshKey() }
    }
    private func contextStepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int, id: String) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack { Text(title); Spacer(); Text(value.wrappedValue.formatted() + " chars").foregroundStyle(.secondary).monospacedDigit() }
        }.accessibilityIdentifier(id)
    }
    private func refreshKey() {
        guard configuration.provider != .chatGPT else { hasKey = false; return }
        do { hasKey = try settings.key(for: configuration) != nil }
        catch { hasKey = false; self.error = error.localizedDescription }
    }
    private func save() {
        do {
            try settings.save(configuration, replacementKey: replacementKey.isEmpty ? nil : replacementKey)
            replacementKey = ""; error = nil; saved = true; refreshKey()
        } catch { self.error = error.localizedDescription; saved = false }
    }
}

private struct ModelResponseControls: View {
    @Binding var configuration: ChatConfiguration
    @ObservedObject var accounts: ChatGPTAccountStore
    let apiKey: () -> String?

    var body: some View {
        let controls = ChatModelControls(provider: configuration.provider, profile: configuration.profile,
                                         subscriptionTiers: accounts.tiers(for: configuration.profile.model),
                                         subscriptionEfforts: accounts.reasoningEfforts(for: configuration.profile.model))
        let canChooseFast = controls.fast != nil
        if !controls.availableEfforts.isEmpty || canChooseFast {
            let credential = canChooseFast ? (configuration.provider == .chatGPT ? accounts.selectedID : apiKey()) : nil
            let fastUnavailable = credential.flatMap { ChatFastRoute(controls, credential: $0) }?.isUnavailable == true
            let prefersFast = !fastUnavailable && configuration.profile.prefersFastResponses == true
            Section {
                if !controls.availableEfforts.isEmpty {
                    Picker("Reasoning effort", selection: Binding(
                        get: { controls.effort },
                        set: { configuration.profile.reasoningEffort = $0?.rawValue }
                    )) {
                        Text("Default").tag(Optional<ChatReasoningEffort>.none)
                        ForEach(controls.availableEfforts) { effort in Text(effort.title).tag(Optional(effort)) }
                    }
                    .accessibilityLabel("Reasoning effort")
                    .accessibilityValue(controls.effort?.title ?? "Default")
                    .accessibilityIdentifier("aiReasoningEffort")
                }
                if canChooseFast {
                    Picker("Speed", selection: Binding(
                        get: { prefersFast },
                        set: { configuration.profile.prefersFastResponses = $0 ? true : nil }
                    )) {
                        Text("Default").tag(false)
                        Text("Fast (costs more)").tag(true)
                    }
                    .disabled(fastUnavailable)
                    .accessibilityLabel("Speed")
                    .accessibilityValue(prefersFast ? "Fast (costs more)" : "Default")
                    .accessibilityIdentifier("aiResponseSpeed")
                }
            } footer: {
                if fastUnavailable {
                    Text("This connection declined Fast. Leaf is using the default speed.")
                } else if canChooseFast {
                    Text("Fast uses your provider’s faster tier and may use more credits or incur higher charges.")
                } else {
                    Text("Higher effort can take longer and use more tokens.")
                }
            }
        }
    }
}
