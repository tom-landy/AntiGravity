import Foundation

struct BridgeConfig: Equatable, Sendable {
    var baseURLString: String
    var token: String

    var normalizedBaseURL: URL? {
        let trimmed = baseURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            withScheme = trimmed
        } else {
            withScheme = "http://\(trimmed)"
        }
        return URL(string: withScheme)
    }

    var isConfigured: Bool {
        normalizedBaseURL != nil && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static let baseURLKey = "antigravity.bridge.baseURL"

    static func load() -> BridgeConfig {
        let savedURL = UserDefaults.standard.string(forKey: baseURLKey) ?? ""
        let savedToken = KeychainStore.loadToken() ?? ""
        return BridgeConfig(baseURLString: savedURL, token: savedToken)
    }

    func save() {
        let cleanedURL = baseURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        UserDefaults.standard.set(cleanedURL, forKey: Self.baseURLKey)
        KeychainStore.saveToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
