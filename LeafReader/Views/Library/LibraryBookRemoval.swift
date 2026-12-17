import SwiftUI

struct LibraryBookRemoval: View {
    @EnvironmentObject private var statisticsHistory: ReadingHistoryStore
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var capture: ReadingPlaceCapture
    @Environment(\.leafTheme) private var theme
    private var language: OfflineMapLanguage { .preferred }
    let book: Book
    let syncIsConnected: Bool
    let cancel: () -> Void
    let remove: () -> Void
    @State private var removePlaces = true
    @State private var removeHistory = true
    @State private var removalError: String?
    private var offersPlaces: Bool { journal.hasHistory(edition: book.fingerprint) || !journal.isAvailable }
    private var offersHistory: Bool { statisticsHistory.hasHistory(book: book.fingerprint) || !statisticsHistory.isAvailable }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: book.title).font(.headline)
                    Text(syncIsConnected
                         ? "This removes the book, its bookmarks and highlights from Leaf on all your devices and from iCloud Drive. Your original file stays in Files."
                         : "This removes the book and its bookmarks from Leaf. Your original file stays in Files.")
                    if offersPlaces {
                        Toggle(isOn: $removePlaces) {
                            Text(verbatim: language.text("Also remove where I read it", "同时删除这本书的阅读地点", "同時刪除這本書的閱讀地點"))
                        }.accessibilityIdentifier("removeBookReadingPlaces")
                    }
                    if offersHistory {
                        Toggle("Also clear its reading history", isOn: $removeHistory)
                            .accessibilityIdentifier("removeBookReadingHistory")
                    }
                }
                Section {
                    Button("Remove from library", role: .destructive, action: confirmRemoval)
                }
            }
            .leafFormStyle()
            .navigationTitle("Remove book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
            .alert(removalError ?? "", isPresented: Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text("Keep the book here and try again.") }
        }
        .tint(theme.accent)
    }

    private func confirmRemoval() {
        if offersPlaces && removePlaces {
            capture.finishBeforeHistoryChange()
            guard journal.deleteHistory(edition: book.fingerprint) else {
                removalError = String(localized: "Could not remove the reading places")
                return
            }
        }
        if offersHistory && removeHistory {
            do { try statisticsHistory.clear(book: book.fingerprint) }
            catch {
                removalError = String(localized: "Could not clear the reading history")
                return
            }
        }
        remove()
    }

}
