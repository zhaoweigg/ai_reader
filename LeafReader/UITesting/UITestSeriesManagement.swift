#if DEBUG
import Foundation

enum UITestSeriesManagement {
    @MainActor static func seed(_ library: LibraryStore, fixture: String) {
        guard !library.books.contains(where: { $0.series != nil }) else { return }
        let first = library.books.first { $0.format == .epub }
        let second = library.books.first { $0.format == .fb2 }
        let pdf = library.books.first { $0.format == .pdf }
        let text = library.books.first { $0.format == .txt }
        if let first { library.update(first.id) { $0.title = "Harbour Vol. 1"; $0.metadataVersion = BookMetadataLoader.version } }
        if let second { library.update(second.id) { $0.title = "Harbour Vol. 3"; $0.metadataVersion = BookMetadataLoader.version } }
        if fixture != "ungrouped", let first, let second {
            library.setSeries(UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Harbour", members: [first.id] + [pdf?.id, fixture == "reader" ? text?.id : nil].compactMap { $0 })
            library.setSeries(UUID(uuidString: "22222222-2222-2222-2222-222222222222")!, name: "Harbour", members: [second.id])
        }
        library.flush()
    }
}
#endif
