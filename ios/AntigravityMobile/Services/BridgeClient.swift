import Foundation

enum BridgeError: LocalizedError {
    case invalidConfiguration
    case invalidResponse
    case unauthorized
    case httpError(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            return "Configure your Bridge URL and Auth Token in Settings."
        case .invalidResponse:
            return "Received an unexpected response from the bridge server."
        case .unauthorized:
            return "Unauthorized — check your Auth Token in Settings."
        case let .httpError(code, message):
            return message.isEmpty ? "Server error (HTTP \(code))." : message
        }
    }
}

private struct ServerErrorPayload: Decodable {
    let detail: String?
}

final class BridgeClient: @unchecked Sendable {
    private let restSession: URLSession
    private let streamSession: URLSession

    init() {
        let restConfig = URLSessionConfiguration.default
        restConfig.timeoutIntervalForRequest = 20
        restConfig.timeoutIntervalForResource = 60
        self.restSession = URLSession(configuration: restConfig)

        let streamConfig = URLSessionConfiguration.default
        streamConfig.timeoutIntervalForRequest = 60
        streamConfig.timeoutIntervalForResource = 3600
        self.streamSession = URLSession(configuration: streamConfig)
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }

    private func makeRequest(
        config: BridgeConfig,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        acceptSSE: Bool = false
    ) throws -> URLRequest {
        guard let baseURL = config.normalizedBaseURL else {
            throw BridgeError.invalidConfiguration
        }
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let url = baseURL.appendingPathComponent(cleanPath)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(acceptSSE ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw BridgeError.invalidResponse
        }
        if (200 ..< 300).contains(http.statusCode) {
            return
        }
        if http.statusCode == 401 {
            throw BridgeError.unauthorized
        }
        let detail = (try? makeDecoder().decode(ServerErrorPayload.self, from: data))?.detail
        let fallback = String(data: data, encoding: .utf8) ?? ""
        throw BridgeError.httpError(statusCode: http.statusCode, message: detail ?? fallback)
    }

    // MARK: - REST Endpoints

    func checkHealth(config: BridgeConfig) async throws -> HealthResponse {
        let request = try makeRequest(config: config, path: "/api/health")
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode(HealthResponse.self, from: data)
    }

    func listWorkspaces(config: BridgeConfig) async throws -> [WorkspaceInfo] {
        let request = try makeRequest(config: config, path: "/api/workspaces")
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode([WorkspaceInfo].self, from: data)
    }

    func listModels(config: BridgeConfig) async throws -> [ModelInfo] {
        let request = try makeRequest(config: config, path: "/api/models")
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode([ModelInfo].self, from: data)
    }

    func listSessions(config: BridgeConfig) async throws -> [SessionSummary] {
        let request = try makeRequest(config: config, path: "/api/sessions")
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode([SessionSummary].self, from: data)
    }

    func createSession(config: BridgeConfig, payload: CreateSessionRequest) async throws -> SessionSummary {
        let body = try makeEncoder().encode(payload)
        let request = try makeRequest(config: config, path: "/api/sessions", method: "POST", body: body)
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode(SessionSummary.self, from: data)
    }

    func getSession(config: BridgeConfig, sessionId: String) async throws -> SessionDetail {
        let request = try makeRequest(config: config, path: "/api/sessions/\(sessionId)")
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode(SessionDetail.self, from: data)
    }

    func updateSession(
        config: BridgeConfig,
        sessionId: String,
        payload: UpdateSessionRequest
    ) async throws -> SessionSummary {
        let body = try makeEncoder().encode(payload)
        let request = try makeRequest(
            config: config,
            path: "/api/sessions/\(sessionId)",
            method: "PATCH",
            body: body
        )
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        return try makeDecoder().decode(SessionSummary.self, from: data)
    }

    func deleteSession(config: BridgeConfig, sessionId: String) async throws {
        let request = try makeRequest(config: config, path: "/api/sessions/\(sessionId)", method: "DELETE")
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
    }

    func cancelTurn(config: BridgeConfig, sessionId: String) async throws -> Bool {
        let request = try makeRequest(
            config: config,
            path: "/api/sessions/\(sessionId)/cancel",
            method: "POST"
        )
        let (data, response) = try await restSession.data(for: request)
        try validate(response: response, data: data)
        let parsed = try makeDecoder().decode(CancelTurnResponse.self, from: data)
        return parsed.canceled
    }

    // MARK: - SSE Streaming

    func streamMessage(
        config: BridgeConfig,
        sessionId: String,
        payload: SendMessageRequest
    ) -> AsyncThrowingStream<BridgeStreamEvent, Error> {
        do {
            let body = try makeEncoder().encode(payload)
            let request = try makeRequest(
                config: config,
                path: "/api/sessions/\(sessionId)/messages/stream",
                method: "POST",
                body: body,
                acceptSSE: true
            )
            return openSSEStream(request: request)
        } catch {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: error)
            }
        }
    }

    func attachEvents(
        config: BridgeConfig,
        sessionId: String
    ) -> AsyncThrowingStream<BridgeStreamEvent, Error> {
        do {
            let request = try makeRequest(
                config: config,
                path: "/api/sessions/\(sessionId)/events",
                method: "GET",
                acceptSSE: true
            )
            return openSSEStream(request: request)
        } catch {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: error)
            }
        }
    }

    private func openSSEStream(request: URLRequest) -> AsyncThrowingStream<BridgeStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await streamSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw BridgeError.invalidResponse
                    }
                    if http.statusCode == 401 {
                        throw BridgeError.unauthorized
                    }
                    guard (200 ..< 300).contains(http.statusCode) else {
                        var collected = Data()
                        for try await byte in bytes {
                            collected.append(byte)
                            if collected.count > 4096 { break }
                        }
                        let detail = (try? makeDecoder().decode(ServerErrorPayload.self, from: collected))?.detail
                        let fallback = String(data: collected, encoding: .utf8) ?? ""
                        throw BridgeError.httpError(
                            statusCode: http.statusCode,
                            message: detail ?? fallback
                        )
                    }

                    let decoder = makeDecoder()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data:") else { continue }
                        let jsonString = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard !jsonString.isEmpty, let data = jsonString.data(using: .utf8) else {
                            continue
                        }
                        if let event = try? decoder.decode(BridgeStreamEvent.self, from: data) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
