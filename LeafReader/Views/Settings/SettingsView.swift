import SwiftUI

struct SettingsView: View {
    @Environment(\.leafTheme) private var theme
    @EnvironmentObject private var sync: ICloudSync
    @EnvironmentObject private var places: ReadingPlaceCapture
    @ObservedObject private var diagnostics = ReaderScrollDiagnostics.shared
    @EnvironmentObject private var history: ReadingHistoryStore
    @Environment(\.readingGoals) private var goals
    @State private var showingGoals = false
    private var historyState: String { !history.settings.enabled ? "Off" : history.settings.paused ? "Paused" : "On" }
    var body: some View {
        NavigationStack {
            Form {
                ReaderAppearanceControls()
                Group {
                    Section("Sync") {
                        NavigationLink { ICloudSyncView() } label: {
                            LabeledContent { Text(sync.isConnected ? "On" : "Off") } label: { Label("iCloud", systemImage: "icloud") }
                        }.accessibilityIdentifier("openICloudSync")
                    }
                    Section("Reading places") {
                        NavigationLink { ReadingPlacesSettingsView() } label: {
                            LabeledContent { Text(!places.isEnabled ? "Off" : places.isPaused ? "Paused" : "On") } label: { Label("Where I read", systemImage: "map") }
                        }.accessibilityIdentifier("openReadingPlaces")
                    }
                    Section("Reading history") {
                        NavigationLink { ReadingHistorySettingsView() } label: {
                            LabeledContent { Text(historyState) } label: { Label("Reading history", systemImage: "clock") }
                        }.accessibilityIdentifier("openReadingHistory")
                        if goals?.isAvailable == true {
                            Button { showingGoals = true } label: {
                                Label("Reading goals", systemImage: "book")
                            }
                            .accessibilityIdentifier("openReadingGoals")
                        }
                    }
                    Section("Reading companion") {
                        NavigationLink("Floating button") { ReaderChatButtonSettings() }.accessibilityIdentifier("openChatButtonSettings")
                        NavigationLink("AI settings") { AISettingsView() }.accessibilityIdentifier("openAISettings")
                    }
                    Section("Book discovery") {
                        NavigationLink("NYT Books connection") { NYTBooksConnectionView() }.accessibilityIdentifier("openNYTBooksConnection")
                    }
                    Section("Bring your library") {
                        formatRow("Books", "EPUB, MOBI, AZW, AZW3, PRC, FB2, FBZ")
                        formatRow("Documents", "PDF, TXT, Markdown, HTML, RTF")
                        formatRow("Comics", "CBZ")
                        Text("Choose DRM-free files up to 100 MB. KFX, ACSM, CBR, and DjVu need conversion before importing.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section {
                        Toggle("Record reader touches", isOn: Binding(get: { diagnostics.isEnabled }, set: { diagnostics.setEnabled($0) }))
                            .accessibilityIdentifier("diagnosticsRecording")
                        HStack {
                            Text("Recorded"); Spacer()
                            Text("\(diagnostics.eventCount) events").foregroundStyle(.secondary)
                                .accessibilityIdentifier("diagnosticsCount").accessibilityValue("\(diagnostics.eventCount)")
                        }
                        if diagnostics.fileSize > 0, let file = diagnostics.file {
                            ShareLink(item: file) { Label("Share recording", systemImage: "square.and.arrow.up") }
                                .accessibilityIdentifier("diagnosticsShare")
                        }
                        Button("Clear recording", role: .destructive) { diagnostics.clear() }
                            .disabled(diagnostics.eventCount == 0).accessibilityIdentifier("diagnosticsClear")
                        NavigationLink("Z-Library website log") { ZLibraryWebsiteLogView(log: .shared) }
                            .accessibilityIdentifier("zlibraryWebsiteLogSettings")
                        NavigationLink("Where I read: visits kept apart") { ReadingPlacesKeptApartView() }
                            .accessibilityIdentifier("placesKeptApartSettings")
                    } header: { Text("Diagnostics") } footer: {
                        Text("For tracking down scrolling and tap problems. While on, Leaf records the book's scroll positions and touch timings, never its text. Share the recording when reporting a problem, then clear it.")
                    }
                    Section("Made for unhurried reading") {
                        Label(sync.isConnected ? "Books sync through your iCloud Drive" : "Books stay on this device", systemImage: sync.isConnected ? "icloud" : "internaldrive")
                        Label("Offline reading; optional AI chat", systemImage: "wifi.slash")
                        NavigationLink("Open-source acknowledgments") { AcknowledgmentsView() }
                        HStack { Text("Leaf"); Spacer(); Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0").foregroundStyle(.secondary) }
                    }
                }.listRowBackground(theme.surface)
            }.leafFormStyle().navigationTitle("Settings").toolbarBackground(theme.canvas, for: .navigationBar)
            .sheet(isPresented: $showingGoals) {
                if let goals { ReadingGoalsSheet(goals: goals) }
            }
        }
    }
    private func formatRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title); Text(detail).font(.caption).foregroundStyle(.secondary) }.padding(.vertical, 3)
    }
}

struct AcknowledgmentsView: View {
    @Environment(\.leafTheme) private var theme
    private let licenses = [
        ("foliate-js", "foliate/LICENSE", "https://github.com/johnfactotum/foliate-js"),
        ("zip.js", "foliate/vendor/zip-lib/LICENSE", "https://github.com/gildas-lormeau/zip.js"),
        ("fflate", "foliate/vendor/fflate-lib/LICENSE", "https://github.com/101arrowz/fflate"),
        ("霞鹜文楷 LXGW WenKai Lite", "fonts/LXGWWenKaiLite-LICENSE.txt", "https://github.com/lxgw/LxgwWenKai-Lite"),
        ("思源宋体 Noto Serif CJK", "fonts/NotoSerifCJK-LICENSE.txt", "https://github.com/notofonts/noto-cjk"),
        ("霞鹜新致宋 LXGW Neo ZhiSong", "fonts/LXGWNeoZhiSong-LICENSE.md", "https://github.com/lxgw/LxgwNeoZhiSong"),
        ("霞鹜新晰黑 LXGW Neo XiHei", "fonts/LXGWNeoXiHei-LICENSE.md", "https://github.com/lxgw/LxgwNeoXiHei")
    ]
    var body: some View {
        List {
            // Data first: the licence texts below are long.
            Section("GeoNames") {
                Link("Project website", destination: URL(string: "https://www.geonames.org/")!)
                Text("Where I read names places on this device from GeoNames place names, licensed under Creative Commons Attribution 4.0 (https://creativecommons.org/licenses/by/4.0/). Leaf keeps towns of 500 people or more and their neighbourhoods, shortened and repacked. Chinese place names come from Wikidata (https://www.wikidata.org/), available under CC0.")
                    .font(.caption).textSelection(.enabled)
                    .accessibilityIdentifier("geonamesAttribution")
            }.listRowBackground(theme.surface)
            ForEach(licenses, id: \.0) { name, path, source in
                Section(name) {
                    Link("Project website", destination: URL(string: source)!)
                    if let root = Bundle.main.url(forResource: "Reader", withExtension: nil), let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) {
                        Text(text).font(.caption).textSelection(.enabled)
                    }
                }.listRowBackground(theme.surface)
            }
            Section {
                Text("The Chinese typefaces are bundled as released, except 思源宋体, which is subset to Chinese, punctuation and Latin characters to save space.").font(.footnote)
                Text("The bundled sample books are original short works created for Leaf. They are included for demonstrating the reader.").font(.footnote)
            }.listRowBackground(theme.surface)
        }.leafFormStyle().navigationTitle("Acknowledgments").navigationBarTitleDisplayMode(.inline)
    }
}
