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
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: ReadingMapPrivacy.text(language)).accessibilityIdentifier("readingMapPrivacy")
                Text(verbatim: BookJourneyCardWording(language: language).text("privacy"))
                    .accessibilityIdentifier("bookJourneyCardPrivacy")
            }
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
            Toggle(isOn: Binding(get: { recovery.isWanted }, set: recoveryToggle)) {
                Text(verbatim: language.text("Keep a recovery copy", "保留恢复副本", "保留復原副本"))
            }
            .disabled(!recovery.settingsReadable || recovery.busy || (!recovery.isEnabled && recovery.pendingDeletion))
            .accessibilityIdentifier("readingPlacesRecoveryToggle")
            // On by default: the copy goes to the folder Leaf syncs with as soon as there is one.
            .task(id: sync.folderName) { await recovery.adoptCandidate() }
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
            // Shown while off as well: choosing a folder turns the copy on, and a row that
            // came and went with the switch made the form lose its place.
            if !recovery.isEnabled && !recovery.pendingDeletion {
                Button { choose(.recovery) } label: {
                    Text(verbatim: language.text("Choose iCloud Drive folder…", "选取 iCloud 云盘文件夹…", "選取 iCloud 雲碟檔案夾…"))
                }
                .disabled(recovery.busy).accessibilityIdentifier("readingPlacesRecoveryChoose")
            } else if recovery.issue != nil, recovery.isEnabled, !recovery.pendingDeletion {
                Button("Retry recovery update") { Task { await recovery.savePending() } }.disabled(recovery.busy)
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
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: language.text(
                    "The recovery copy includes exact positions and their times, or approximate positions and their times when Precise Location is off. Leaf does not encrypt this file.",
                    "恢复副本包含精确位置及定位时间。关闭“精确位置”后，副本保存大致位置及定位时间。Leaf 不会加密此文件。",
                    "復原副本包含精確位置及定位時間。關閉「精確位置」後，副本保留大致位置及定位時間。Leaf 不會加密此檔案。"
                )).accessibilityIdentifier("readingPlacesRecoveryContents")
                Text(verbatim: wording.status(wanted: recovery.isWanted, folder: recovery.isEnabled ? recovery.folderName : nil,
                                              removing: recovery.pendingDeletion && !recovery.isEnabled,
                                              syncFolder: sync.folderName, issue: recovery.issue))
                    .accessibilityIdentifier("readingPlacesRecoveryStatus")
                // What the system reported, so a copy that cannot be kept can be explained.
                if let detail = recovery.issueDetail {
                    Text(verbatim: language.text("Details: ", "详细信息：", "詳細資訊：") + detail)
                        .font(.caption2).accessibilityIdentifier("readingPlacesRecoveryDetail")
                }
            }
        }
    }

    private var wording: ReadingPlacesRecoveryWording { ReadingPlacesRecoveryWording(language: language) }

    private func recoveryToggle(_ enabled: Bool) {
        guard enabled else {
            // Only a copy that exists needs the question about removing it.
            if recovery.isEnabled { showTurnOff = true } else { recovery.turnOff() }
            return
        }
        recovery.turnOn()
        if sync.readingPlacesRecoveryCandidate != nil { Task { await recovery.adoptCandidate() } }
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

    private func explanation(for issue: ReadingPlacesRecovery.Issue) -> String { wording.explanation(for: issue) }
}

/// The words of the recovery copy's state, apart from the view so each state can be checked.
struct ReadingPlacesRecoveryWording {
    let language: OfflineMapLanguage

    /// - Parameters:
    ///   - folder: the verified iCloud Drive folder the copy is kept in, when there is one.
    ///   - syncFolder: the folder Leaf syncs with, which the copy uses when it can.
    func status(wanted: Bool, folder: String?, removing: Bool, syncFolder: String?, issue: ReadingPlacesRecovery.Issue?) -> String {
        if removing, let issue {
            let failed = language.text("Off, but Leaf couldn’t remove this device’s copy from iCloud Drive. The copy may still be there. Leaf tries again when you next open it, or you can retry above.",
                                       "已关闭，但 Leaf 未能从 iCloud 云盘移除本设备的副本，副本可能仍在那里。下次打开 Leaf 时会重试，你也可以在上方重试。",
                                       "已關閉，但 Leaf 未能從 iCloud 雲碟移除本裝置的副本，副本可能仍在那裡。下次打開 Leaf 時會重試，你也可以在上方重試。")
            guard issue == .sharedFolder else { return failed }
            // The one cause the reader can clear.
            return failed + language.text(" This folder or copy is shared. Stop sharing it so Leaf can remove the copy.",
                                          "这个文件夹或副本已共享，请停止共享，Leaf 才能移除副本。", "這個檔案夾或副本已共享，請停止共享，Leaf 才能移除副本。")
        }
        if removing {
            return language.text("Off. Leaf is removing this device’s copy from iCloud Drive.",
                                 "已关闭。Leaf 正在从 iCloud 云盘移除本设备的副本。", "已關閉。Leaf 正在從 iCloud 雲碟移除本裝置的副本。")
        }
        guard wanted else {
            let off = language.text("Off. Losing this device means losing its reading map.",
                                    "已关闭。丢失这部设备就会丢失它的阅读地图。", "已關閉。遺失這部裝置就會遺失它的閱讀地圖。")
            // Restoring a copy can fail while the copy itself is off.
            return issue.map { off + " " + explanation(for: $0) } ?? off
        }
        if let folder {
            let kept = language.text("On. Leaf keeps a private copy of this device’s reading places in iCloud Drive › \(folder). Keep that folder unshared: Leaf refuses a shared folder, but it cannot see the folders above the one you chose.",
                                     "已开启。Leaf 会在 iCloud 云盘 › \(folder) 中保留本设备阅读地点的私人副本。请勿共享该文件夹：Leaf 会拒绝已共享的文件夹，但无法查看所选文件夹的上层文件夹。",
                                     "已開啟。Leaf 會在 iCloud 雲碟 › \(folder) 中保留本裝置閱讀地點的私人副本。請勿共享該檔案夾：Leaf 會拒絕已共享的檔案夾，但無法查看所選檔案夾的上層檔案夾。")
            return issue.map { kept + " " + explanation(for: $0) } ?? kept
        }
        let waiting = language.text("On, but nothing is saved yet. ", "已开启，但尚未保存。", "已開啟，但尚未儲存。")
        if let issue { return waiting + explanation(for: issue) }
        if let syncFolder {
            return waiting + language.text("Leaf will keep the copy in iCloud Drive › \(syncFolder), the folder it syncs with.",
                                           "Leaf 会把副本保存在用于同步的 iCloud 云盘 › \(syncFolder) 文件夹中。", "Leaf 會把副本儲存在用於同步的 iCloud 雲碟 › \(syncFolder) 檔案夾中。")
        }
        return waiting + language.text("Leaf needs a folder in iCloud Drive. Choose one here, or set up Settings › iCloud and Leaf will use that folder.",
                                       "Leaf 需要一个 iCloud 云盘文件夹。请在此处选取，或在“设置 › iCloud”中设置，Leaf 会使用该文件夹。",
                                       "Leaf 需要一個 iCloud 雲碟檔案夾。請在此處選取，或在「設定 › iCloud」中設定，Leaf 會使用該檔案夾。")
    }

    func explanation(for issue: ReadingPlacesRecovery.Issue) -> String {
        switch issue {
        case .verifyFolder: return language.text("Leaf couldn’t verify that this iCloud Drive folder is private. Reading places stay on this device.", "Leaf 无法确认这个 iCloud 云盘文件夹是私人的。阅读地点仍保存在本设备上。", "Leaf 無法確認這個 iCloud 雲碟檔案夾是私人的。閱讀地點仍保存在本裝置上。")
        case .notICloud: return language.text("That folder is on this device, not in iCloud Drive, so a copy there would be lost with the phone. Choose a folder under iCloud Drive.", "该文件夹在本设备上，不在 iCloud 云盘中，手机丢失时副本也会丢失。请选取 iCloud 云盘中的文件夹。", "該檔案夾在本裝置上，不在 iCloud 雲碟中，手機遺失時副本也會遺失。請選取 iCloud 雲碟中的檔案夾。")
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
