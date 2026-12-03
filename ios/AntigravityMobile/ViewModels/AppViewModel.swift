import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class AppViewModel {
    var config: BridgeConfig
    var health: HealthResponse?
    var connectionError: String?
    var isLoading = false

    var sessions: [SessionSummary] = []
    var workspaces: [WorkspaceInfo] = []
    var models: [ModelInfo] = []

    var selectedSessionId: String?
    var messagesBySession: [String: [MessageRecord]] = [:]
    var streamingSessionIds: Set<String> = []

    var showSettings = false
    var showNewSessionSheet = false
    var bannerError: String?

    private let client = BridgeClient()
    private var streamTasks: [String: Task<Void, Never>] = [:]

    init() {
        let loaded = BridgeConfig.load()
        self.config = loaded
        if !loaded.isConfigured {
            self.showSettings = true
        }
    }

    var selectedSession: SessionSummary? {
        guard let id = selectedSessionId else { return nil }
        return sessions.first(where: { $0.id == id })
    }

    func messages(for sessionId: String) -> [MessageRecord] {
        messagesBySession[sessionId] ?? []
    }

    func isStreaming(sessionId: String) -> Bool {
        streamingSessionIds.contains(sessionId)
            || (sessions.first(where: { $0.id == sessionId })?.isRunning == true)
    }

    func saveConfigAndReconnect(_ newConfig: BridgeConfig) async {
        config = newConfig
        config.save()
        await refreshAll()
        if connectionError == nil {
            showSettings = false
        }
    }

    func testConnection(using candidate: BridgeConfig) async -> Result<HealthResponse, Error> {
        do {
            let result = try await client.checkHealth(config: candidate)
            return .success(result)
        } catch {
            return .failure(error)
        }
    }

    func handlePairingURL(_ url: URL) async {
        guard url.scheme == "antigravity", url.host == "pair",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems
        else { return }

        let server = items.first(where: { $0.name == "url" })?.value ?? ""
        let token = items.first(where: { $0.name == "token" })?.value ?? ""
        guard !server.isEmpty, !token.isEmpty else { return }

        let updated = BridgeConfig(baseURLString: server, token: token)
        await saveConfigAndReconnect(updated)
    }

    func refreshAll() async {
        guard config.isConfigured else {
            health = nil
            connectionError = nil
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let fetchedHealth = try await client.checkHealth(config: config)
            self.health = fetchedHealth
            self.connectionError = nil

            async let sessionsReq = client.listSessions(config: config)
            async let workspacesReq = client.listWorkspaces(config: config)
            async let modelsReq = client.listModels(config: config)

            let (fetchedSessions, fetchedWorkspaces, fetchedModels) = try await (
                sessionsReq,
                workspacesReq,
                modelsReq
            )

            self.sessions = fetchedSessions
            self.workspaces = fetchedWorkspaces
            self.models = fetchedModels

            if let currentId = selectedSessionId,
               fetchedSessions.contains(where: { $0.id == currentId }) {
                await loadSessionDetail(currentId)
            } else if selectedSessionId == nil, let first = fetchedSessions.first {
                selectedSessionId = first.id
                await loadSessionDetail(first.id)
            }
        } catch {
            self.health = nil
            self.connectionError = error.localizedDescription
        }
    }

    func handleForegroundReturn() async {
        guard config.isConfigured else { return }
        if let sid = selectedSessionId {
            await loadSessionDetail(sid)
        } else {
            await refreshAll()
        }
    }

    func selectSession(_ sessionId: String) async {
        selectedSessionId = sessionId
        await loadSessionDetail(sessionId)
    }

    func loadSessionDetail(_ sessionId: String) async {
        do {
            let detail = try await client.getSession(config: config, sessionId: sessionId)
            upsertSession(detail.session)
            messagesBySession[sessionId] = detail.messages

            if detail.session.isRunning, streamTasks[sessionId] == nil {
                reattachStream(for: sessionId)
            } else if !detail.session.isRunning {
                streamingSessionIds.remove(sessionId)
            }
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func createSession(
        title: String? = nil,
        workspace: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        mode: String? = nil
    ) async -> SessionSummary? {
        do {
            let payload = CreateSessionRequest(
                title: title,
                workspace: workspace,
                model: model,
                effort: effort,
                mode: mode
            )
            let created = try await client.createSession(config: config, payload: payload)
            sessions.insert(created, at: 0)
            messagesBySession[created.id] = []
            selectedSessionId = created.id
            bannerError = nil
            return created
        } catch {
            bannerError = error.localizedDescription
            return nil
        }
    }

    func updateSession(
        _ sessionId: String,
        title: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        mode: String? = nil
    ) async {
        do {
            let updated = try await client.updateSession(
                config: config,
                sessionId: sessionId,
                payload: UpdateSessionRequest(title: title, model: model, effort: effort, mode: mode)
            )
            upsertSession(updated)
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func deleteSession(_ sessionId: String) async {
        streamTasks[sessionId]?.cancel()
        streamTasks.removeValue(forKey: sessionId)
        streamingSessionIds.remove(sessionId)

        do {
            try await client.deleteSession(config: config, sessionId: sessionId)
            sessions.removeAll(where: { $0.id == sessionId })
            messagesBySession.removeValue(forKey: sessionId)
            DraftStore.clear(for: sessionId)
            if selectedSessionId == sessionId {
                selectedSessionId = sessions.first?.id
                if let nextId = selectedSessionId {
                    await loadSessionDetail(nextId)
                }
            }
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func sendMessage(in sessionId: String, content: String) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming(sessionId: sessionId) else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        bannerError = nil
        DraftStore.clear(for: sessionId)

        let optimisticUser = MessageRecord(
            id: "local-user-\(UUID().uuidString)",
            sessionId: sessionId,
            role: "user",
            content: trimmed,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            status: "completed",
            toolCalls: [],
            usage: nil,
            durationSeconds: nil,
            errorMessage: nil
        )
        let optimisticAssistant = MessageRecord(
            id: "local-assistant-\(UUID().uuidString)",
            sessionId: sessionId,
            role: "assistant",
            content: "",
            createdAt: ISO8601DateFormatter().string(from: Date()),
            status: "streaming",
            toolCalls: [],
            usage: nil,
            durationSeconds: nil,
            errorMessage: nil
        )

        var list = messagesBySession[sessionId] ?? []
        list.append(optimisticUser)
        list.append(optimisticAssistant)
        messagesBySession[sessionId] = list
        streamingSessionIds.insert(sessionId)
        markSessionRunning(sessionId, running: true)

        let activeModel = sessions.first(where: { $0.id == sessionId })?.model
        let activeEffort = sessions.first(where: { $0.id == sessionId })?.effort
        let payload = SendMessageRequest(content: trimmed, model: activeModel, effort: activeEffort)
        let currentConfig = config

        streamTasks[sessionId]?.cancel()
        streamTasks[sessionId] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.streamTasks.removeValue(forKey: sessionId)
                self.streamingSessionIds.remove(sessionId)
                self.markSessionRunning(sessionId, running: false)
            }

            do {
                let stream = self.client.streamMessage(
                    config: currentConfig,
                    sessionId: sessionId,
                    payload: payload
                )
                for try await event in stream {
                    self.applyStreamEvent(
                        event,
                        sessionId: sessionId,
                        optimisticUserId: optimisticUser.id,
                        optimisticAssistantId: optimisticAssistant.id
                    )
                }
                await self.refreshSessionSummaryOnly(sessionId)
            } catch {
                // If network dropped mid-stream, try refreshing persisted state from bridge
                if Task.isCancelled { return }
                self.bannerError = error.localizedDescription
                self.markOptimisticAssistantFailed(
                    sessionId: sessionId,
                    fallbackMessageId: optimisticAssistant.id,
                    errorText: error.localizedDescription
                )
            }
        }
    }

    func cancelTurn(in sessionId: String) async {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        do {
            _ = try await client.cancelTurn(config: config, sessionId: sessionId)
        } catch {
            bannerError = error.localizedDescription
        }
        streamTasks[sessionId]?.cancel()
        streamTasks.removeValue(forKey: sessionId)
        streamingSessionIds.remove(sessionId)
        markSessionRunning(sessionId, running: false)
        await loadSessionDetail(sessionId)
    }

    // MARK: - Internal Event Handling

    private func reattachStream(for sessionId: String) {
        streamingSessionIds.insert(sessionId)
        let currentConfig = config
        streamTasks[sessionId] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.streamTasks.removeValue(forKey: sessionId)
                self.streamingSessionIds.remove(sessionId)
                self.markSessionRunning(sessionId, running: false)
            }
            do {
                let stream = self.client.attachEvents(config: currentConfig, sessionId: sessionId)
                for try await event in stream {
                    if event.type == "connected", event.isRunning == false {
                        break
                    }
                    self.applyStreamEvent(
                        event,
                        sessionId: sessionId,
                        optimisticUserId: nil,
                        optimisticAssistantId: nil
                    )
                    if event.type == "turn_complete" {
                        break
                    }
                }
                await self.loadSessionDetail(sessionId)
            } catch {
                if !Task.isCancelled {
                    self.bannerError = error.localizedDescription
                }
            }
        }
    }

    private func applyStreamEvent(
        _ event: BridgeStreamEvent,
        sessionId: String,
        optimisticUserId: String?,
        optimisticAssistantId: String?
    ) {
        var list = messagesBySession[sessionId] ?? []

        switch event.type {
        case "turn_started":
            if let realUser = event.userMessage,
               let optId = optimisticUserId,
               let idx = list.firstIndex(where: { $0.id == optId }) {
                list[idx] = realUser
            }
            if let realAssistant = event.assistantMessage {
                if let optId = optimisticAssistantId,
                   let idx = list.firstIndex(where: { $0.id == optId }) {
                    list[idx] = realAssistant
                } else if !list.contains(where: { $0.id == realAssistant.id }) {
                    list.append(realAssistant)
                }
            }

        case "text_delta":
            guard let delta = event.delta, !delta.isEmpty else { return }
            if let idx = targetAssistantIndex(in: list, messageId: event.messageId, fallbackId: optimisticAssistantId) {
                list[idx].content += delta
            }

        case "tool_update":
            guard let tool = event.tool else { return }
            if let idx = targetAssistantIndex(in: list, messageId: event.messageId, fallbackId: optimisticAssistantId) {
                if let existingToolIdx = list[idx].toolCalls.firstIndex(where: { $0.id == tool.id }) {
                    list[idx].toolCalls[existingToolIdx] = tool
                } else {
                    list[idx].toolCalls.append(tool)
                    list[idx].toolCalls.sort { $0.stepIndex < $1.stepIndex }
                }
            }

        case "error":
            if let err = event.error {
                bannerError = err
                if let idx = targetAssistantIndex(in: list, messageId: event.messageId, fallbackId: optimisticAssistantId) {
                    list[idx].errorMessage = err
                    list[idx].status = "error"
                }
            }

        case "turn_complete":
            if let completed = event.message {
                if let idx = targetAssistantIndex(in: list, messageId: completed.id, fallbackId: optimisticAssistantId) {
                    list[idx] = completed
                } else {
                    list.append(completed)
                }
            }
            streamingSessionIds.remove(sessionId)
            markSessionRunning(sessionId, running: false)
            UINotificationFeedbackGenerator().notificationOccurred(.success)

        default:
            break
        }

        messagesBySession[sessionId] = list
    }

    private func targetAssistantIndex(
        in list: [MessageRecord],
        messageId: String?,
        fallbackId: String?
    ) -> Int? {
        if let messageId, let idx = list.lastIndex(where: { $0.id == messageId }) {
            return idx
        }
        if let fallbackId, let idx = list.lastIndex(where: { $0.id == fallbackId }) {
            return idx
        }
        return list.lastIndex(where: { $0.role == "assistant" })
    }

    private func markOptimisticAssistantFailed(
        sessionId: String,
        fallbackMessageId: String,
        errorText: String
    ) {
        guard var list = messagesBySession[sessionId],
              let idx = list.lastIndex(where: { $0.id == fallbackMessageId || $0.status == "streaming" })
        else { return }
        list[idx].status = "error"
        list[idx].errorMessage = errorText
        messagesBySession[sessionId] = list
    }

    private func upsertSession(_ session: SessionSummary) {
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx] = session
        } else {
            sessions.insert(session, at: 0)
        }
    }

    private func markSessionRunning(_ sessionId: String, running: Bool) {
        if let idx = sessions.firstIndex(where: { $0.id == sessionId }) {
            sessions[idx].isRunning = running
        }
    }

    private func refreshSessionSummaryOnly(_ sessionId: String) async {
        do {
            let fetched = try await client.listSessions(config: config)
            self.sessions = fetched
        } catch {
            // Non-fatal background metadata sync
        }
    }
}
