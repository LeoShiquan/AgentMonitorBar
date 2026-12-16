import Foundation

enum MonitorClientError: LocalizedError {
    case invalidOrigin
    case offline(String)
    case handshakeFailed(String)
    case unauthorized
    case httpError(Int, String)
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidOrigin:
            return "服务地址无效（仅允许本机 127.0.0.1 或 localhost）"
        case let .offline(msg):
            return msg
        case let .handshakeFailed(msg):
            return msg
        case .unauthorized:
            return "监控密钥校验失败，请重试"
        case let .httpError(code, msg):
            return "监控接口异常 (HTTP \(code))：\(msg)"
        case let .decodingFailed(msg):
            return "解析监控数据失败：\(msg)"
        }
    }
}

protocol MonitorSessionFetching: Sendable {
    var hubOrigin: String { get }
    func fetchSessions() async throws -> SessionsResponse
    func resolvedHubOrigin() async -> String
    func markSessionSeen(id: String, anchor: TimeInterval?) async
}

extension MonitorSessionFetching {
    func resolvedHubOrigin() async -> String {
        self.hubOrigin
    }

    func markSessionSeen(id: String, anchor: TimeInterval?) async {}
}

actor MonitorClient: MonitorSessionFetching {
    let hubOrigin: String
    private var candidateOrigins: [String]
    private var activeOrigin: String
    private let session: URLSession
    private var viewerKey: String?
    private var viewerKeyOrigin: String?

    init(hubOrigin: String? = nil) {
        let envOrigin = ProcessInfo.processInfo.environment["AGENT_MONITOR_ORIGIN"]
        let defaultOrigin = UserDefaults.standard.string(forKey: "agentmonitorbar.hubOrigin")
        let explicit = hubOrigin ?? envOrigin ?? defaultOrigin
        let candidates = MonitorLogic.candidateHubOrigins(explicit: explicit)
        self.candidateOrigins = candidates
        let initial = candidates.first ?? MonitorLogic.defaultHubOrigin
        self.hubOrigin = initial
        self.activeOrigin = initial

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 6.0
        self.session = URLSession(configuration: config)
    }

    func configureEmbeddedEndpoint(_ endpoint: EmbeddedBackendEndpoint) {
        self.activeOrigin = endpoint.origin
        self.viewerKey = endpoint.viewerKey
        self.viewerKeyOrigin = endpoint.origin
        if !self.candidateOrigins.contains(endpoint.origin) {
            self.candidateOrigins.insert(endpoint.origin, at: 0)
        } else {
            self.candidateOrigins.removeAll { $0 == endpoint.origin }
            self.candidateOrigins.insert(endpoint.origin, at: 0)
        }
    }

    func resolvedHubOrigin() async -> String {
        self.activeOrigin
    }

    func fetchSessions() async throws -> SessionsResponse {
        var order: [String] = [self.activeOrigin]
        for origin in self.candidateOrigins where !order.contains(origin) {
            order.append(origin)
        }
        if let primary = self.candidateOrigins.first, self.activeOrigin != primary {
            order = self.candidateOrigins
        }

        var lastError: Error = MonitorClientError.offline("无法连接本地监控服务 (\(self.hubOrigin))")
        for origin in order {
            do {
                let response = try await self.fetchSessions(from: origin)
                self.activeOrigin = origin
                return response
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    func markSessionSeen(id: String, anchor: TimeInterval?) async {
        let origin = self.activeOrigin
        guard let url = URL(string: "\(origin)/api/sessions/seen") else { return }
        let key: String
        if let cached = self.viewerKey, self.viewerKeyOrigin == origin {
            key = cached
        } else if let fetched = try? await self.performHandshake(origin: origin) {
            self.viewerKey = fetched
            self.viewerKeyOrigin = origin
            key = fetched
        } else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-Viewer-Key")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["id": id]
        if let anchor, anchor > 0 {
            payload["anchor"] = anchor
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await self.session.data(for: request)
    }

    private func fetchSessions(from origin: String) async throws -> SessionsResponse {
        if self.viewerKey == nil || self.viewerKeyOrigin != origin {
            let key = try await self.performHandshake(origin: origin)
            self.viewerKey = key
            self.viewerKeyOrigin = origin
        }

        do {
            return try await self.requestSessions(origin: origin, key: self.viewerKey ?? "")
        } catch MonitorClientError.unauthorized {
            let refreshedKey = try await self.performHandshake(origin: origin)
            self.viewerKey = refreshedKey
            self.viewerKeyOrigin = origin
            return try await self.requestSessions(origin: origin, key: refreshedKey)
        }
    }

    private func performHandshake(origin: String) async throws -> String {
        guard let url = URL(string: "\(origin)/monitor/") else {
            throw MonitorClientError.invalidOrigin
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue(origin, forHTTPHeaderField: "Origin")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await self.session.data(for: request)
        } catch {
            throw MonitorClientError.offline("无法连接本地监控服务 (\(origin))")
        }

        guard let http = response as? HTTPURLResponse else {
            throw MonitorClientError.handshakeFailed("监控服务返回了无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw MonitorClientError.httpError(http.statusCode, "监控服务尚未就绪")
        }
        guard let html = String(data: data, encoding: .utf8),
              let key = MonitorLogic.extractViewerKey(fromHTML: html) else {
            throw MonitorClientError.handshakeFailed("无法提取 VIEWER_KEY")
        }
        return key
    }

    private func requestSessions(origin: String, key: String) async throws -> SessionsResponse {
        guard let url = URL(string: "\(origin)/monitor/api/sessions") else {
            throw MonitorClientError.invalidOrigin
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(key, forHTTPHeaderField: "X-Viewer-Key")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await self.session.data(for: request)
        } catch {
            throw MonitorClientError.offline("监控服务已断开 (\(origin))")
        }

        guard let http = response as? HTTPURLResponse else {
            throw MonitorClientError.httpError(0, "无效的 HTTP 响应")
        }
        if http.statusCode == 403 {
            throw MonitorClientError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw MonitorClientError.httpError(http.statusCode, "获取任务列表失败")
        }

        do {
            return try JSONDecoder().decode(SessionsResponse.self, from: data)
        } catch {
            throw MonitorClientError.decodingFailed(error.localizedDescription)
        }
    }
}
