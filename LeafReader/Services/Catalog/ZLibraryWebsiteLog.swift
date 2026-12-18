import SwiftUI
import UIKit
import Network
import WebKit

/// What Leaf's Z-Library browser did, for the reader to read and copy when the website will
/// not load. Fixed words, counts, HTTP statuses, the names of other websites, of cookies and
/// of answer headers, a few headers the server sets about itself, and the browser's name:
/// never a cookie's value, an account detail, or the path or query of an address. Of what the
/// website sent, only the first words of a "too many requests" answer, masked by `words`.
@MainActor final class ZLibraryWebsiteLog: ObservableObject {
    static let shared = ZLibraryWebsiteLog()
    static let limit = 200
    @Published private(set) var entries: [String] = []
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private let monitor = NWPathMonitor()
    init() { monitor.start(queue: .global(qos: .utility)) }
    /// Which kind of connection the phone is using, in a word.
    var network: String {
        let path = monitor.currentPath
        guard path.status == .satisfied else { return "none" }
        if path.usesInterfaceType(.wifi) { return "Wi-Fi" }
        if path.usesInterfaceType(.cellular) { return "mobile data" }
        return path.usesInterfaceType(.wiredEthernet) ? "cable" : "other"
    }

    private static var knownBrowserName: String?
    /// The name (user agent) Leaf's browser gives a website. Every web view of the app gives
    /// the same one, so a new, empty one is asked: it always has a page to answer from.
    static func browserName() async -> String {
        if let knownBrowserName { return knownBrowserName }
        let name = (try? await WKWebView().evaluateJavaScript("navigator.userAgent")) as? String ?? ""
        if !name.isEmpty { knownBrowserName = name }
        return name
    }

    /// The headers a server sets about itself, never about the reader.
    static let namedHeaders = ["server", "retry-after", "x-zbackend", "x-zproxy", "dw-served-by", "dw-cache-status", "via"]
    /// What kind of answer this is and who sent it: its type and length, the headers above,
    /// and the names (not the values) of the others.
    static func answer(type: String?, length: Int64?, headers: [String: String]) -> String {
        let fields = headers.reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        var parts = ["type \(type.map { plain($0, limit: 48) }.flatMap { $0.isEmpty ? nil : $0 } ?? "not given")"]
        if let length, length >= 0 { parts.append("length \(length)") }
        for name in namedHeaders { if let value = fields[name].map({ plain($0, limit: 48) }), !value.isEmpty { parts.append("\(name) \(value)") } }
        let others = fields.keys.filter { !namedHeaders.contains($0) && !["content-type", "content-length"].contains($0) }
            .map { plain($0, limit: 32) }.filter { !$0.isEmpty }.sorted()
        if !others.isEmpty { parts.append("other headers: \(others.prefix(24).joined(separator: ", "))") }
        return parts.joined(separator: " · ")
    }
    static func answer(_ response: URLResponse) -> String {
        let fields = ((response as? HTTPURLResponse)?.allHeaderFields ?? [:]).reduce(into: [String: String]()) { result, item in
            if let key = item.key as? String, let value = item.value as? String { result[key] = value }
        }
        return answer(type: response.mimeType, length: response.expectedContentLength, headers: fields)
    }
    /// Plain characters only, cut short: for names and for what a server says about itself.
    static func plain(_ text: String, limit: Int) -> String {
        String(text.filter { $0.isASCII && ($0.isLetter || $0.isNumber || " ./;=+_-:,()".contains($0)) }.prefix(limit))
    }
    /// The first words of an answer's text, safe to pass on. Everything that could name the
    /// reader is masked: anything like an email address, and every run of letters and digits
    /// that holds a digit or is longer than a word (identifiers, addresses, codes, tokens).
    static func words(_ text: String, limit: Int = 160) -> String {
        var result = "", run = ""
        func close() {
            guard !run.isEmpty else { return }
            let masked = run.contains("@") || run.contains(where: \.isNumber) || run.count > 24
            result += masked ? "#" : run.trimmingCharacters(in: CharacterSet(charactersIn: "._%+-"))
            run = ""
        }
        for character in text.prefix(2048) {
            if character.isASCII, character.isLetter || character.isNumber || "@._%+-".contains(character) { run.append(character) }
            else {
                close()
                if character.isASCII, " {}[]\":,;!?'()/<>=".contains(character) { result.append(character) }
                else if character.isNewline || character == "\t" { result.append(" ") }
            }
        }
        close()
        let short = result.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(short.prefix(limit))
    }

    func note(_ event: String, at date: Date = Date()) {
        entries.append("\(clock.string(from: date)) \(event)")
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }

    var text: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let header = "Leaf \(version) (\(build)) · iOS \(UIDevice.current.systemVersion) · Z-Library website log"
        return ([header] + (entries.isEmpty ? ["Nothing recorded since Leaf was opened."] : entries)).joined(separator: "\n")
    }
}

/// The log, to read and to copy or share.
struct ZLibraryWebsiteLogView: View {
    @ObservedObject var log: ZLibraryWebsiteLog
    @ObservedObject private var test = ZLibraryWebsiteTest.shared
    @EnvironmentObject private var catalog: ZLibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    /// Inside the website sheet the log is its own sheet and needs a way back.
    var closes = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("What Leaf’s Z-Library browser did since Leaf was opened. It has no cookie values, account details or page addresses. Of a page it keeps only the first words of a “too many requests” answer, with every number, code and address masked.")
                    .font(.footnote).foregroundStyle(.secondary)
                // Finds out what a limit or a refusal is tied to. It repairs nothing.
                VStack(alignment: .leading, spacing: 6) {
                    Button { Task { await test.run(origin: catalog.origin.url, own: catalog.websiteData, log: log) } } label: {
                        HStack { if test.running { ProgressView() }; Text(test.running ? "Testing…" : "Test the connection") }
                    }.buttonStyle(.bordered).disabled(test.running).accessibilityIdentifier("zlibraryWebsiteTest")
                    Text("Loads the website’s front page up to four ways: a new browser, one with only the account’s cookies, Leaf’s own, and one under Safari’s name. Some ten requests, up to a minute. What each got is added below; then copy the log.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let reading = test.reading {
                        Text(reading).font(.footnote).accessibilityIdentifier("zlibraryWebsiteTestReading")
                    }
                }
                Text(log.text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("zlibraryWebsiteLogText")
            }.padding()
        }
        .navigationTitle("Website log").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if closes { ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } } }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(copied ? "Copied" : "Copy") { UIPasteboard.general.string = log.text; copied = true }
                    .accessibilityIdentifier("zlibraryWebsiteLogCopy")
                ShareLink(item: log.text) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share")
            }
        }
    }
}
