import SwiftUI
import UniformTypeIdentifiers

/// The recovery and journal controls hosted by the Where I read setup screen.
struct ReadingPlacesPrivacySettings: View {
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var recovery: ReadingPlacesRecovery
    @EnvironmentObject private var sync: ICloudSync
    @Environment(\.leafTheme) private var theme
    let beforeHistoryChange: () -> Void
    private var language: OfflineMapLanguage { .preferred }

    @State private var importing = false
    @State private var purpose: Purpose = .recovery
    @State private var showTurnOff = false
    @State private var showDeleteAll = false
    @State private var failed = false
    @State private var restoreFolder: URL?
    @State private var restoreSources: [ReadingPlacesRecovery.Source] = []
    @State private var restoreSource: ReadingPlacesRecovery.Source?
    @State private var showSources = false

    private enum Purpose { case recovery, restore }

    var body: some View {
        recoverySection
        Section {
            NavigationLink {
                ReadingPlacesHiddenView()
            } label: {
                LabeledContent {
                    Text(journal.hiddenAreas.count, format: .number).foregroundStyle(.secondary)
                } label: {
                    Text(verbatim: language.text("Hidden places", "隐藏的地点", "隱藏的地點"))
                }
            }
            .accessibilityIdentifier("readingPlacesHidden")
            Button(role: .destructive) { showDeleteAll = true } label: {
                Text(verbatim: language.text("Delete all reading places", "删除所有阅读地点", "刪除所有閱讀地點"))
            }.accessibilityIdentifier("readingPlacesDeleteAll")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            if purpose == .recovery { Task { await recovery.enable(in: folder) } }
            else { Task { await findCopies(in: folder) } }
        }
        .sheet(isPresented: $showSources) { restoreSheet }
        .confirmationDialog("Turn off and remove this device’s recovery copy?", isPresented: $showTurnOff, titleVisibility: .visible) {
            Button("Turn off and remove copy", role: .destructive) { recovery.turnOff() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your reading places stay on this device.") }
        .confirmationDialog("Delete all reading places?", isPresented: $showDeleteAll, titleVisibility: .visible) {
            Button("Delete all reading places", role: .destructive) {
                beforeHistoryChange()
                failed = !journal.reset()
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your books, highlights and notes stay in Leaf.") }
        .alert("Could not change reading places", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }

    private var recoverySection: some View {
        Section {
            Toggle(isOn: Binding(get: { recovery.isEnabled }, set: recoveryToggle)) {
                Text(verbatim: language.text("Keep a recovery copy", "保留恢复副本", "保留復原副本"))
            }
            .disabled(!recovery.settingsReadable || recovery.busy || (!recovery.isEnabled && recovery.pendingDeletion))
            .accessibilityIdentifier("readingPlacesRecoveryToggle")
            if let folder = recovery.folderName {
                LabeledContent("iCloud Drive", value: folder)
            }
            if let saved = recovery.lastSaved {
                LabeledContent("Last saved") { Text(saved, format: .relative(presentation: .named)) }
            }
            if recovery.pendingDeletion {
                Label("Recovery copy deletion pending", systemImage: "clock")
                Button("Retry recovery update") { Task { await recovery.savePending() } }.disabled(recovery.busy)
            }
            if let status = recovery.issue {
                Text(verbatim: explanation(for: status)).font(.footnote).foregroundStyle(.secondary)
                if !recovery.isEnabled && !recovery.pendingDeletion {
                    Button("Choose another private folder…") { choose(.recovery) }
                } else if !recovery.pendingDeletion {
                    Button("Retry recovery update") { Task { await recovery.savePending() } }.disabled(recovery.busy)
                }
            }
            Button("Restore a recovery copy…") {
                if let folder = sync.readingPlacesRecoveryCandidate { Task { await findCopies(in: folder) } }
                else { choose(.restore) }
            }.disabled(recovery.busy)
            if sync.readingPlacesRecoveryCandidate != nil {
                Button("Choose folder to restore from…") { choose(.restore) }.disabled(recovery.busy)
            }
        } header: {
            Text(verbatim: language.text("If you lose this phone", "如果丢失这部手机", "如果遺失這部手機"))
        } footer: {
            if !recovery.isEnabled && !recovery.pendingDeletion {
                Text(verbatim: language.text("Losing this device means losing its reading map.", "丢失这部设备就会丢失它的阅读地图。", "遺失這部裝置就會遺失它的閱讀地圖。"))
            }
        }
    }

    private func recoveryToggle(_ enabled: Bool) {
        if !enabled { showTurnOff = true; return }
        if let folder = sync.readingPlacesRecoveryCandidate { Task { await recovery.enable(in: folder) } }
        else { choose(.recovery) }
    }

    private func choose(_ purpose: Purpose) {
        self.purpose = purpose
        importing = true
    }

    private func findCopies(in folder: URL) async {
        let sources = await recovery.recoverySources(in: folder)
        guard recovery.issue == nil else { return }
        restoreFolder = folder
        restoreSources = sources
        showSources = true
    }

    private var restoreSheet: some View {
        NavigationStack {
            List {
                if restoreSources.isEmpty {
                    Text("There are no reading places copies in this folder.").foregroundStyle(.secondary)
                }
                ForEach(restoreSources) { source in
                    Button { restoreSource = source } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.savedAt, format: .dateTime.month().day().year().hour().minute())
                            Text("Copy \(source.id.uuidString.suffix(6))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .leafFormStyle()
            .navigationTitle("Restore reading places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showSources = false } } }
            .confirmationDialog("Restore this copy?", isPresented: Binding(get: { restoreSource != nil },
                set: { if !$0 { restoreSource = nil } }), presenting: restoreSource) { source in
                Button("Replace reading places", role: .destructive) {
                    guard let folder = restoreFolder else { return }
                    Task {
                        if await recovery.restore(device: source.id, in: folder, beforeReplace: beforeHistoryChange) {
                            showSources = false
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This replaces the reading places on this device. It keeps your books and highlights and does not turn on location access.")
            }
            .safeAreaInset(edge: .bottom) {
                if let issue = recovery.issue {
                    Text(verbatim: explanation(for: issue)).padding()
                        .foregroundStyle(theme.foreground).background(theme.surface)
                }
            }
        }
    }

    private func explanation(for issue: ReadingPlacesRecovery.Issue) -> String {
        switch issue {
        case .verifyFolder: return language.text("Leaf couldn’t verify that this iCloud Drive folder is private. Reading places stay on this device.", "Leaf 无法确认这个 iCloud 云盘文件夹是私人的。阅读地点仍保存在本设备上。", "Leaf 無法確認這個 iCloud 雲碟檔案夾是私人的。閱讀地點仍保存在本裝置上。")
        case .sharedFolder: return language.text("This folder or recovery copy is shared. Reading places stay on this device.", "这个文件夹或恢复副本已共享。阅读地点仍保存在本设备上。", "這個檔案夾或復原副本已共享。閱讀地點仍保存在本裝置上。")
        case .downloadPending: return language.text("iCloud Drive is preparing the latest copy. Try again when it finishes.", "iCloud 云盘正在准备最新的副本，完成后请重试。", "iCloud 雲碟正在準備最新的副本，完成後請重試。")
        case .uploadPending: return language.text("iCloud Drive hasn’t confirmed the update yet.", "iCloud 云盘尚未确认更新。", "iCloud 雲碟尚未確認更新。")
        case .stale: return language.text("This copy is older than the reading history Leaf has already verified.", "此副本早于 Leaf 已验证的阅读记录。", "此副本早於 Leaf 已驗證的閱讀記錄。")
        case .unavailable: return language.text("The recovery copy isn’t available right now.", "恢复副本暂时无法使用。", "復原副本暫時無法使用。")
        }
    }
}

private struct ReadingPlacesHiddenView: View {
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @State private var couldNotReveal = false
    private var language: OfflineMapLanguage { .preferred }

    var body: some View {
        List {
            if journal.hiddenAreas.isEmpty { Text("There are no hidden reading places.").foregroundStyle(.secondary) }
            ForEach(journal.hiddenAreas) { area in
                Button {
                    couldNotReveal = !journal.setHidden(false, area: area.id)
                } label: {
                    LabeledContent {
                        Text(verbatim: language.text("Reveal place", "恢复显示", "恢復顯示"))
                    } label: {
                        Text(verbatim: area.title ?? language.text("Reading area", "阅读区域", "閱讀區域"))
                    }
                }
                .accessibilityIdentifier("revealHiddenReadingPlace")
            }
        }
        .leafFormStyle()
        .navigationTitle(language.text("Hidden places", "隐藏的地点", "隱藏的地點"))
        .readingPlacesPrivacyShield()
        .alert("Could not reveal this place", isPresented: $couldNotReveal) { Button("OK", role: .cancel) {} }
    }
}
