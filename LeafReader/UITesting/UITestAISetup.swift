#if DEBUG
import Foundation

/// AI settings that were saved before this launch. Seeded once, so a relaunch keeps
/// what the app has saved since.
enum UITestAISetup {
    static func seed(_ setup: String, defaults: UserDefaults, credentials: any ChatCredentialStore) {
        let key = "ai.configuration"
        guard defaults.data(forKey: key) == nil else { return }
        switch setup {
        case "anthropic":
            var configuration = ChatConfiguration()
            configuration.provider = .anthropic
            defaults.set(try? JSONEncoder().encode(configuration), forKey: key)
        case "retired":
            let endpoint = "https://ai.example.test/v1/chat/completions"
            defaults.set(Data("""
            {"provider":"chatCompletions","sharePage":false,"recordTraces":false,
             "profiles":{"chatCompletions":{"model":"example-model","endpoint":"\(endpoint)","maxOutputTokens":2048,"legacyTokenLimit":true}},
             "agentLimits":{},"contextLimits":{"characters":8000,"before":2400,"after":1200}}
            """.utf8), forKey: key)
            try? credentials.write("not-a-real-key", account: "chatCompletions|" + endpoint)
        default: break
        }
    }
}
#endif
