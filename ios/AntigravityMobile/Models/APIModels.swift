import Foundation

struct TokenUsage: Codable, Equatable, Sendable {
    var inputTokens: Int
    var outputTokens: Int
    var thinkingTokens: Int
    var cacheReadTokens: Int
    var totalTokens: Int
}

struct ToolCallRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var stepIndex: Int
    var name: String
    var state: String // "ACTIVE", "DONE", "ERROR"
    var parametersJson: String
    var output: String?
    var errorMessage: String?
    var durationSeconds: Double?

    var isActive: Bool { state == "ACTIVE" }
    var isError: Bool { state == "ERROR" }
}

struct MessageRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var sessionId: String
    var role: String // "user", "assistant", "system"
    var content: String
    var createdAt: String
    var status: String // "streaming", "completed", "error", "canceled"
    var toolCalls: [ToolCallRecord]
    var usage: TokenUsage?
    var durationSeconds: Double?
    var errorMessage: String?

    var isUser: Bool { role == "user" }
    var isStreaming: Bool { status == "streaming" }
}

struct SessionSummary: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var workspace: String
    var model: String?
    var effort: String?
    var mode: String?
    var agyConversationId: String?
    var createdAt: String
    var updatedAt: String
    var messageCount: Int
    var isRunning: Bool

    var workspaceName: String {
        let name = URL(fileURLWithPath: workspace).lastPathComponent
        return name.isEmpty ? workspace : name
    }
}

struct SessionDetail: Codable, Equatable, Sendable {
    var session: SessionSummary
    var messages: [MessageRecord]
}

struct CreateSessionRequest: Codable, Sendable {
    var title: String?
    var workspace: String?
    var model: String?
    var effort: String?
    var mode: String?
}

struct UpdateSessionRequest: Codable, Sendable {
    var title: String?
    var model: String?
    var effort: String?
    var mode: String?
}

struct SendMessageRequest: Codable, Sendable {
    var content: String
    var model: String?
    var effort: String?
}

struct CancelTurnResponse: Codable, Sendable {
    var canceled: Bool
}

struct ModelInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    var slug: String
    var label: String

    var id: String { slug }
}

struct WorkspaceInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    var name: String
    var path: String
    var isGitRepo: Bool

    var id: String { path }
}

struct HealthResponse: Codable, Equatable, Sendable {
    var status: String
    var version: String
    var demoMode: Bool
    var agyAvailable: Bool
    var agyVersion: String?
    var hostname: String
    var workspacesCount: Int
}

struct BridgeStreamEvent: Codable, Sendable {
    var type: String
    var sessionId: String?
    var messageId: String?
    var delta: String?
    var tool: ToolCallRecord?
    var message: MessageRecord?
    var userMessage: MessageRecord?
    var assistantMessage: MessageRecord?
    var error: String?
    var agyConversationId: String?
    var isRunning: Bool?
}
