#if DEBUG
import os
import SwiftUI

/// Selected before LeafReaderApp initializes, so Library and account services never start.
struct UITestFeatureGuideApp: App {
    private let catalog: FeatureGuideCatalog?
    private let theme: ReadingTheme
    private let largeText: Bool

    init() {
        URLProtocol.registerClass(GuideOfflineProtocol.self)
        catalog = try? Self.loadFixtures()
        theme = UITesting.environment("LEAF_UI_GUIDE_THEME").flatMap(ReadingTheme.init(rawValue:)) ?? .day
        largeText = UITesting.environment("LEAF_UI_GUIDE_LARGE_TEXT") == "1"
    }

    var body: some Scene {
        WindowGroup {
            if let catalog {
                GuideTestSettings(catalog: catalog)
                    .environment(\.leafTheme, theme)
                    .preferredColorScheme(theme.colorScheme)
                    .tint(theme.accent)
                    .dynamicTypeSize(largeText ? .accessibility5 : .large)
                    .background(alignment: .bottomTrailing) {
                        if UITesting.flag(.sceneGeometryFixture) {
                            UITestSceneGeometryBridge().frame(width: 2, height: 2)
                        }
                    }
            } else {
                Text("Guide fixtures failed to load")
            }
        }
    }

    private static func loadFixtures() throws -> FeatureGuideCatalog {
        // Without fixtures the host shows the guide that ships in the app.
        guard let payload = UITesting.environment("LEAF_UI_GUIDE_FIXTURES") else {
            return try FeatureGuideCatalog.bundled.get()
        }
        guard let data = Data(base64Encoded: payload),
              let versionString = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let version = FeatureGuideVersion(versionString) else { throw CocoaError(.fileReadCorruptFile) }
        let files = try JSONDecoder().decode([String: Data].self, from: data)
        func resource(_ name: String) throws -> Data {
            guard let data = files[name] else { throw CocoaError(.fileReadNoSuchFile) }
            return data
        }
        return try FeatureGuideCatalog.decode(manifest: resource("manifest.json"), appVersion: version, areaData: resource)
    }
}

private struct GuideTestSettings: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var path = NavigationPath()
    @State private var showingHelp = false
    @State private var probeResult = ""
    @State private var baseline: GuideStoreSnapshot?

    let catalog: FeatureGuideCatalog

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                NavigationLink("Leaf guide", value: GuideTestPage.guide)
                Button("Help with Reading history") { showingHelp = true }
                if UITesting.environment("LEAF_UI_GUIDE_PROBES") == "1" {
                    Button("Check isolation", action: checkIsolation)
                    Text(verbatim: probeResult)
                        .accessibilityIdentifier("guide-probe-result")
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.canvas)
            .navigationTitle("Settings")
            .navigationDestination(for: GuideTestPage.self) { _ in
                FeatureGuideHome(catalog: catalog, search: FeatureGuideSearch(catalog: catalog), path: $path) { path.append($0) }
            }
            .navigationDestination(for: FeatureGuideDestination.self) { destination in
                Text(verbatim: destination.rawValue)
                    .accessibilityIdentifier("guide-test-destination")
                    .navigationTitle(Text(verbatim: destination.guideControlName))
            }
            .sheet(isPresented: $showingHelp) {
                if let entry = catalog.entry(id: FeatureGuideHelp.history.entryID) {
                    FeatureGuideHelpSheet(catalog: catalog, entry: entry)
                        .dynamicTypeSize(textSize)
                }
            }
            .task {
                if baseline == nil { baseline = try? GuideStoreSnapshot() }
            }
        }
    }

    private func checkIsolation() {
        let writes = (try? GuideStoreSnapshot()) != baseline || baseline == nil
        let requests = GuideOfflineProtocol.requestCount
        // Keep the trap active until the test ends. The positive control itself never leaves the app.
        Task {
            let url = URL(string: "https://leaf-guide.invalid/offline-probe")!
            do {
                _ = try await URLSession.shared.data(from: url)
                probeResult = "Offline trap failed"
            } catch {
                let proof = GuideOfflineProtocol.requestCount == requests + 1
                let storesMatch = !writes && (try? GuideStoreSnapshot()) == baseline
                probeResult = "Requests: \(requests); stores match: \(storesMatch); trap confirmed: \(proof)"
            }
        }
    }
}

private enum GuideTestPage: Hashable {
    case guide
}

private struct GuideStoreSnapshot: Equatable {
    let files: [String: Data]
    let defaults: NSDictionary

    init() throws {
        let manager = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        var files: [String: Data] = [:]
        for path in ["Documents", "Library/Application Support", "Library/Preferences"] {
            let root = home.appendingPathComponent(path)
            guard manager.fileExists(atPath: root.path) else { continue }
            guard let urls = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
                throw CocoaError(.fileReadUnknown)
            }
            for case let url as URL in urls {
                if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    files[url.path] = try Data(contentsOf: url)
                }
            }
        }
        self.files = files
        defaults = NSDictionary(dictionary: UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:])
    }
}

private final class GuideOfflineProtocol: URLProtocol {
    private static let count = OSAllocatedUnfairLock(initialState: 0)
    static var requestCount: Int { count.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "https" || request.url?.scheme == "http"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.count.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
#endif
