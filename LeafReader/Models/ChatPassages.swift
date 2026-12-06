import Foundation

/// Book text that reached the provider for one completed reply, saved with that reply so
/// the reader can check the answer against it later: offline, without the book file and
/// without asking the provider again. It is a copy of what was sent, never a new lookup,
/// so a reply saved before this existed, or one that used no book text, has none.
///
/// The passages live inside their reply (`ReaderChatMessage.passages`): they are saved,
/// synced and deleted with it and with nothing else. A request never includes them.
struct ChatPassages: Codable, Equatable {
    /// Most passages saved with one reply.
    static let savedLimit = 6
    /// Most characters saved from one passage.
    static let savedCharacters = 800
    /// Passages shown when the list is first opened.
    static let previewCount = 3
    /// Characters of a passage shown before “Show more”.
    static let previewCharacters = 400

    /// Where the reader was when the question was asked: no text after it was sent.
    struct Cutoff: Codable, Equatable {
        /// The section the reader was in, counted from 0 as the book's text index counts.
        var section: Int
        /// UTF-16 offset of the reader's place in that section's plain text.
        var offset: Int
        /// The reader's progress through the book then, 0...1, when it was known.
        var progress: Double?
    }

    /// The edition the text came from: the book file's fingerprint.
    var edition: String
    var cutoff: Cutoff?
    /// The saved passages, most direct first: recap source blocks, then passages the
    /// model read, then search results. At most `savedLimit`.
    var excerpts: [ChatPassage]
    /// Distinct passages that reached the provider, whether saved or not.
    var total: Int

    init(edition: String, cutoff: Cutoff?, excerpts: [ChatPassage], total: Int) {
        self.edition = edition; self.cutoff = cutoff; self.excerpts = excerpts; self.total = max(total, excerpts.count)
    }
    /// Saved passages also arrive from other devices and later versions. Whatever cannot
    /// be read is left out, so the reply itself always opens; sizes are bounded again.
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        edition = String(((try? container?.decode(String.self, forKey: .edition)) ?? "").prefix(200))
        cutoff = (try? container?.decodeIfPresent(Cutoff.self, forKey: .cutoff)) ?? nil
        let saved = (try? container?.decode([Unreadable<ChatPassage>].self, forKey: .excerpts)) ?? []
        excerpts = saved.compactMap(\.value).prefix(Self.savedLimit).map(\.bounded)
        total = max(excerpts.count, (try? container?.decode(Int.self, forKey: .total)) ?? 0)
    }
    private struct Unreadable<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    var isEmpty: Bool { excerpts.isEmpty }
    /// Only some of what was sent is saved.
    var isSample: Bool { total > excerpts.count }
}

/// One stretch of book text as the provider received it.
///
/// `section`, `start` and `length` name the place in the book's plain text, in the
/// coordinates of `BookTextIndex` (section index, UTF-16 offsets). A later conversion from
/// that place to a reader location would start from these three fields and `edition`.
struct ChatPassage: Codable, Equatable {
    /// How the text reached the provider. Order is how direct the evidence is.
    enum Kind: String, Codable, CaseIterable {
        /// A source block given to the provider with the request, referenced by the reply.
        case source
        /// A passage the model asked to read.
        case read
        /// A search result.
        case search
        var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }
    var kind: Kind
    var section: Int
    /// The chapter label that was sent with the text; empty when the book gave none.
    var chapter: String
    /// UTF-16 offset of the text's first character in the section's plain text.
    var start: Int
    /// UTF-16 length of what the provider received from there. More than `text` holds
    /// when the saved copy was shortened.
    var length: Int
    /// The provider's text from `start`, up to `ChatPassages.savedCharacters` characters.
    var text: String
    /// The result that carried this passage ended inside it: the provider received
    /// nothing of the passage after `length`.
    var cut: Bool

    /// The saved copy holds less than the provider received.
    var isShortened: Bool { text.utf16.count < length }
    /// The chapter label, or the section's number when the book gave no label.
    var label: String {
        let label = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? "Section \(section + 1)" : label
    }
    var bounded: ChatPassage {
        var copy = self
        copy.text = String(text.prefix(ChatPassages.savedCharacters)); copy.chapter = String(chapter.prefix(200))
        copy.section = max(0, section); copy.start = max(0, start); copy.length = max(copy.text.utf16.count, length)
        return copy
    }
}
