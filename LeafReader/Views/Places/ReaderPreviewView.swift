import SwiftUI

/// A remembered passage shown on its real page, read-only. Turning pages here is looking,
/// not reading: the saved place, Continue reading, Recap, listening and Finished stay as they
/// were. Only Read from here opens the book at this place.
struct ReaderPreviewView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let bookID: UUID
    let locator: String
    /// Where this is, e.g. "Chapter 4 · 31–35%" or "pp. 48–51".
    let caption: String
    let onReadFromHere: () -> Void

    var body: some View {
        if let book = library.book(bookID), let url = library.fileURL(book), library.isDownloaded(book),
           FileManager.default.fileExists(atPath: url.path) {
            ReaderPreviewContent(book: book, url: url, library: library, locator: locator, caption: caption,
                                 close: { dismiss() }, readFromHere: onReadFromHere)
        } else {
            NavigationStack {
                ContentUnavailableView {
                    Label("Book file needed", systemImage: "doc.questionmark")
                } description: {
                    Text("This book's file isn't on this device, so the passage can't be shown. Its recorded chapters and pages stay here.")
                }
                .accessibilityIdentifier("placePreviewUnavailable")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close") { dismiss() }.accessibilityIdentifier("closePlacePreview")
                    }
                }
            }
        }
    }
}

private struct ReaderPreviewContent: View {
    let book: Book
    let url: URL
    let caption: String
    let close: () -> Void
    let readFromHere: () -> Void
    @StateObject private var model: ReaderModel
    @AppStorage("reader.fontSize") private var fontSize = 19.0
    @AppStorage("reader.lineHeight") private var lineHeight = 1.65
    @AppStorage("reader.font") private var font = "Georgia"
    @AppStorage("reader.boldText") private var boldText = false
    @AppStorage("reader.theme") private var themeName = ReadingTheme.day.rawValue
    @AppStorage("reader.scrolling") private var scrolling = false
    @AppStorage("reader.horizontalMargin") private var horizontalMargin = 20.0
    @AppStorage("reader.verticalMargin") private var verticalMargin = 12.0
    @AppStorage("reader.paragraphSpacing") private var paragraphSpacing = 0.65
    private var theme: ReadingTheme { ReadingTheme(rawValue: themeName) ?? .day }
    private var preferences: ReaderPreferences {
        ReaderPreferences(fontSize: fontSize, lineHeight: lineHeight, font: font, theme: theme, scrolling: scrolling,
                          horizontalMargin: horizontalMargin, verticalMargin: verticalMargin, paragraphSpacing: paragraphSpacing, boldText: boldText)
    }

    init(book: Book, url: URL, library: LibraryStore, locator: String, caption: String, close: @escaping () -> Void, readFromHere: @escaping () -> Void) {
        self.book = book; self.url = url; self.caption = caption; self.close = close; self.readFromHere = readFromHere
        _model = StateObject(wrappedValue: ReaderModel(bookID: book.id, library: library, initialLocator: locator, isPreview: true))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if book.format == .pdf { PDFBookSurface(model: model, url: url, theme: theme) }
                else { WebBookSurface(model: model, url: url, preferences: preferences) }
                if model.isLocked {
                    ContentUnavailableView("This PDF is locked", systemImage: "lock.doc",
                                           description: Text("Open the book to enter its password."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.background)
                        .accessibilityIdentifier("placePreviewLocked")
                } else if let error = model.error {
                    ContentUnavailableView("This passage could not be shown", systemImage: "book.closed", description: Text(error))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.background)
                } else if !model.isReady {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.background)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            .accessibilityIdentifier("placePreviewBook")
            footer
        }
        .background(theme.background.ignoresSafeArea())
        .foregroundStyle(theme.foreground)
        .readingPlacesPrivacyShield()
        .accessibilityAction(.escape, close)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("Close preview").accessibilityIdentifier("closePlacePreview")
            VStack(spacing: 2) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(caption).font(.caption).foregroundStyle(theme.foreground.opacity(0.65)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("placePreviewCaption")
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .tint(theme.accent)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Text("Previewing doesn't move your place.").font(.caption).foregroundStyle(theme.foreground.opacity(0.65))
                .multilineTextAlignment(.center)
            Button(action: readFromHere) {
                Text(model.isLocked ? "Open book" : "Read from here").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).tint(theme.accent).foregroundStyle(theme.onAccent)
            .accessibilityLabel(model.isLocked ? "Open \(book.title)" : "Read from here: \(book.title), \(caption)")
            .accessibilityIdentifier("placePreviewReadFromHere")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}
