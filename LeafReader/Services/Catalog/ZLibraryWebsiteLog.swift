import SwiftUI
import UIKit

/// What Leaf's Z-Library browser did, for the reader to read and copy when the website will
/// not load. Fixed words, counts, HTTP statuses, the names of other websites and of cookies
/// only: never a cookie's value, an account detail, anything from a page, or the path or
/// query of an address.
@MainActor final class ZLibraryWebsiteLog: ObservableObject {
    static let shared = ZLibraryWebsiteLog()
    static let limit = 200
    @Published private(set) var entries: [String] = []
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func note(_ event: String) {
        entries.append("\(clock.string(from: Date())) \(event)")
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
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    /// Inside the website sheet the log is its own sheet and needs a way back.
    var closes = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("What Leaf’s Z-Library browser did since Leaf was opened. It has no cookie values, account details, page content or page addresses.")
                    .font(.footnote).foregroundStyle(.secondary)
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
