import Foundation

/// Persists unsent composer drafts per session ID so prompts are never lost across app switches.
enum DraftStore {
    private static let prefix = "antigravity.draft."

    static func load(for sessionId: String) -> String {
        UserDefaults.standard.string(forKey: prefix + sessionId) ?? ""
    }

    static func save(_ text: String, for sessionId: String) {
        let key = prefix + sessionId
        if text.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(text, forKey: key)
        }
    }

    static func clear(for sessionId: String) {
        UserDefaults.standard.removeObject(forKey: prefix + sessionId)
    }
}
