import SwiftUI

/// Settings › iCloud: choose the iCloud Drive folder that carries the library
/// between devices, and manage which book files stay on this one.
struct ICloudSyncView: View {
    @EnvironmentObject private var sync: ICloudSync
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @State private var choosing = false
    @State private var confirmingStop = false

    var body: some View {
        Form {
            Section {
                ICloudSyncStatusHeader(title: title, subtitle: subtitle, syncing: sync.status == .syncing)
            }
            if sync.isConnected, !missing.isEmpty {
                Section {
                    ForEach(missing.prefix(Self.missingLimit)) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.book)
                            Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }.accessibilityElement(children: .combine).accessibilityIdentifier("syncMissingRecording-\(item.book)")
                    }
                    if missing.count > Self.missingLimit { Text("And \(missing.count - Self.missingLimit) more").foregroundStyle(.secondary) }
                } header: { Text(missing.count == 1 ? "Missing voice recording" : "Missing voice recordings") } footer: {
                    Text("The audio is neither on this device nor in iCloud Drive. Each note and its passage are kept, and the recording comes back when a device that still has it syncs.")
                }
            }
            if sync.isConnected {
                Section {
                    LabeledContent("Folder", value: sync.folderName ?? "Leaf")
                    if !sync.isInICloud {
                        Label("This folder is on this device, not in iCloud Drive. Choose a folder under iCloud Drive to reach your other devices.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Toggle(isOn: $sync.keepBooks) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep books on this device")
                            Text("Off: a book downloads when you open it").font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("syncKeepBooks")
                    Button("Sync Now") { Task { await sync.syncNow() } }.accessibilityIdentifier("syncNow")
                }
                Section("Storage") {
                    LabeledContent("Books on this device", value: bytes(sync.localBookBytes))
                    LabeledContent("Books, covers and voice notes in iCloud Drive", value: bytes(sync.cloudBytes))
                    Button("Remove Downloaded Books") { sync.removeDownloads() }
                        .disabled(sync.localBookBytes == 0).accessibilityIdentifier("syncRemoveDownloads")
                }
                Section {
                    Button("Stop Syncing", role: .destructive) { confirmingStop = true }.accessibilityIdentifier("syncStop")
                } footer: {
                    Text("What is on this device stays here, and iCloud Drive keeps its copy. Other devices keep syncing. To use another folder, stop syncing, then choose the new folder.")
                }
            } else {
                Section {
                    Button { choosing = true } label: { Label("Choose iCloud Drive Folder…", systemImage: "folder.badge.plus") }
                        .accessibilityIdentifier("syncChooseFolder")
                } footer: {
                    Text("Create a folder named Leaf in iCloud Drive, then choose it here and on your other iPhone or iPad. Your library, progress, highlights, notes, Ask Leaf conversations and reading settings move through it.")
                }
            }
            Section("What syncs") {
                Label("Books, covers, reading progress and bookmarks", systemImage: "books.vertical")
                Label("Highlights, notes and voice recordings", systemImage: "highlighter")
                Label("Series, your verdicts and Today’s portion", systemImage: "square.stack")
                Label("Ask Leaf conversations", systemImage: "bubble.left.and.bubble.right")
                Label("Reading, voice, AI and Discover settings, and quick prompts", systemImage: "slider.horizontal.3")
                Label("The books-in-a-year goal and the books that count", systemImage: "target")
            }
            Section {
                Label("API keys and sign-ins", systemImage: "key")
                    .foregroundStyle(.secondary)
            } footer: {
                Text("Enter keys and sign in again on a new device. Reading history, the weekly target, goal reminders, search caches and the floating button’s position also stay on each device. Where I read does not sync; its recovery copy has its own switch.")
            }
        }
        .leafFormStyle().navigationTitle("iCloud").navigationBarTitleDisplayMode(.inline)
        .guideHelp(.iCloud)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { sync.choose(url) }
        }
        .confirmationDialog("Stop syncing this device?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Stop Syncing", role: .destructive) { sync.disconnect() }
        } message: {
            Text("Books that are only in iCloud Drive stay listed as “Not downloaded”. Reconnect to download them.")
        }
    }

    private static let missingLimit = 5
    private struct MissingRecording: Identifiable { let id: UUID, book: String, detail: String }
    /// The notes whose audio the last sync could not find; one deleted or recorded again since drops out.
    private var missing: [MissingRecording] {
        guard !sync.missingRecordings.isEmpty else { return [] }
        return library.books.flatMap { book in
            book.annotations.compactMap { note in
                guard let voice = note.voiceNote, sync.missingRecordings.contains(voice.id) else { return nil }
                return MissingRecording(id: voice.id, book: book.title, detail: "\(voice.durationLabel) on “\(note.text)”")
            }
        }
    }
    private var title: String {
        switch sync.status {
        case .off: return "Not set up"
        case .syncing: return "Syncing…"
        case .upToDate:
            // One line, so the header stays as tall as it is while syncing.
            return missing.isEmpty ? "Up to date" : "\(missing.count) recording\(missing.count == 1 ? "" : "s") missing"
        case .failed: return "Couldn’t sync"
        }
    }
    private var subtitle: String {
        if case .failed(let message) = sync.status { return message }
        guard sync.isConnected else { return "Keep your library in iCloud Drive to move it to another device." }
        let books = library.books.count, notes = library.books.reduce(0) { $0 + $1.annotations.count }
        let when = sync.lastSynced.map { "Synced " + $0.formatted(.relative(presentation: .named)) } ?? "Not synced yet"
        let except = missing.isEmpty ? "" : ", except for \(missing.count) missing voice recording\(missing.count == 1 ? "" : "s")"
        return "\(when)\(except) · \(books) book\(books == 1 ? "" : "s") · \(notes) \(notes == 1 ? "highlight or note" : "highlights and notes")"
    }
    private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
}

/// Keep the surrounding settings still when the spinner appears or a recent
/// sync changes from “now” to “2 seconds ago”. Longer errors can still expand.
struct ICloudSyncStatusHeader: View {
    let title: String
    let subtitle: String
    let syncing: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "icloud.fill").font(.title2).foregroundStyle(.white)
                .frame(width: 46, height: 46).background(Color.blue.gradient, in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).accessibilityIdentifier("syncStatus")
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2...)
            }
            Spacer(minLength: 0)
            ZStack { if syncing { ProgressView() } }.frame(width: 20, height: 20)
        }.padding(.vertical, 4)
            .accessibilityElement(children: .contain).accessibilityIdentifier("syncStatusHeader")
    }
}
