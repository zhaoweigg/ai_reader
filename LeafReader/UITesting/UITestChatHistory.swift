import Foundation

#if DEBUG
/// A long saved conversation for the scroll-back tests: numbered exchanges, written once
/// into each conversation a test opens. Shipping builds never create messages.
@MainActor enum UITestChatHistory {
    /// The passages of the saved reply `LEAF_UI_CHAT_PASSAGES` adds: six saved of nine sent,
    /// a long one whose saved copy is shortened, one the result limit cut, one from a
    /// section without a chapter label, and one in Chinese.
    static var passages: ChatPassages {
        let long = (1...60).map { "Sentence \($0) of the lamp room passage." }.joined(separator: " ")
        func passage(_ kind: ChatPassage.Kind, _ section: Int, _ chapter: String, _ text: String, sent: Int? = nil, cut: Bool = false) -> ChatPassage {
            ChatPassage(kind: kind, section: section, chapter: chapter, start: section * 40, length: sent ?? text.utf16.count, text: text, cut: cut)
        }
        return ChatPassages(edition: "ui-test-edition", cutoff: .init(section: 6, offset: 120, progress: 0.42), excerpts: [
            passage(.read, 1, "Chapter 2: The Lamp Room", String(long.prefix(ChatPassages.savedCharacters)), sent: 2000),
            passage(.read, 4, "", "The keeper climbed the last stairs and saw the fleet turning for the harbour, lantern after lan", cut: true),
            passage(.search, 2, "第三章 归航", "船队在黄昏时分回到港口，守灯人数着每一盏灯，直到最后一艘船靠岸。"),
            passage(.search, 0, "Chapter 1: Dusk", "Mara lit the lamp at dusk and counted the ships."),
            passage(.search, 3, "Chapter 4: Fog", "By morning the fog had taken the far shore, and the keeper wrote one line in the logbook."),
            passage(.search, 5, "Chapter 6: The Logbook", "The logbook listed every ship that passed the light that winter.")
        ], total: 9)
    }

    static func seed(_ store: ChatHistoryStore) {
        if UITesting.flag(.chatPassages), let latest = try? store.page(before: nil, after: nil, limit: 1), latest.messages.isEmpty {
            var answer = ReaderChatMessage(isUser: false, text: "Saved reply: the keeper saw the fleet come home.")
            answer.trace = ChatTrace(steps: ["searched “keeper” (7)", "read Chapter 2: The Lamp Room"])
            answer.passages = passages
            try? store.save([ReaderChatMessage(isUser: true, text: "What did the keeper see?"), answer], draft: nil)
        }
        guard let exchanges = UITesting.value(.chatHistory).flatMap({ Int($0) }), exchanges > 0,
              let latest = try? store.page(before: nil, after: nil, limit: 1), latest.messages.isEmpty else { return }
        var messages: [ReaderChatMessage] = []
        for index in 1...min(exchanges, 400) {
            messages.append(ReaderChatMessage(isUser: true, text: "Question \(index)"))
            messages.append(ReaderChatMessage(isUser: false, text: "Answer \(index): what the reader asked in question \(index), explained over a few lines so that a screen holds only a handful of exchanges."))
        }
        try? store.save(messages, draft: nil)
    }
}
#endif
