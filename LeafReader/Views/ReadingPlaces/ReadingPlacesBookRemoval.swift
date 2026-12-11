import SwiftUI

struct ReadingPlacesBookRemoval: View {
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var capture: ReadingPlaceCapture
    @Environment(\.leafTheme) private var theme
    private var language: OfflineMapLanguage { .preferred }
    let book: Book
    let syncIsConnected: Bool
    let cancel: () -> Void
    let remove: () -> Void
    @State private var removePlaces = true
    @State private var couldNotRemovePlaces = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: book.title).font(.headline)
                    Text(syncIsConnected
                         ? "This removes the book, its bookmarks and highlights from Leaf on all your devices and from iCloud Drive. Your original file stays in Files."
                         : "This removes the book and its bookmarks from Leaf. Your original file stays in Files.")
                    Toggle(isOn: $removePlaces) {
                        Text(verbatim: language.text("Also remove where I read it", "同时删除这本书的阅读地点", "同時刪除這本書的閱讀地點"))
                    }.accessibilityIdentifier("removeBookReadingPlaces")
                }
                Section {
                    Button("Remove from library", role: .destructive) {
                        capture.finishBeforeHistoryChange()
                        guard !removePlaces || journal.deleteHistory(edition: book.fingerprint) else {
                            couldNotRemovePlaces = true
                            return
                        }
                        remove()
                    }
                }
            }
            .leafFormStyle()
            .navigationTitle("Remove book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
            .alert("Could not remove the reading places", isPresented: $couldNotRemovePlaces) {
                Button("OK", role: .cancel) {}
            } message: { Text("Keep the book here and try again.") }
        }
        .tint(theme.accent)
    }
}
