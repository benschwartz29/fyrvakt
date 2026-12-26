import Foundation

enum APIError: LocalizedError {
    case unauthorized
    case invalidURL
    case insecureURL
    case server(String)
    case network(Error)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "This iPhone is no longer paired."
        case .invalidURL: "That doesn't look like a server address."
        case .insecureURL: "The server must use https:// (plain http is only allowed for localhost)."
        case .server(let message): message
        case .network(let error): "Can't reach the server: \(error.localizedDescription)"
        }
    }
}

/// Refuses redirects so the device token is never sent anywhere but the paired server.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct APIClient: Sendable {
    let baseURL: URL
    let token: String?

    init(baseURL: URL, token: String?) {
        self.baseURL = baseURL
        self.token = token
    }

    init(credentials: Credentials) {
        self.init(baseURL: credentials.serverURL, token: credentials.token)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(s)"))
        }
        return decoder
    }()

    /// Accepts "instinct-bridge.you.workers.dev" or a full URL; only https (or http to localhost).
    static func validateServerURL(_ raw: String) throws -> URL {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard var comps = URLComponents(string: s), let host = comps.host, !host.isEmpty else { throw APIError.invalidURL }
        let isLocal = host == "localhost" || host == "127.0.0.1"
        guard comps.scheme == "https" || (comps.scheme == "http" && isLocal) else { throw APIError.insecureURL }
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        guard let url = comps.url else { throw APIError.invalidURL }
        return url
    }

    private struct ErrorBody: Decodable { let error: String }
    private struct OK: Decodable { let ok: Bool }

    private func request<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [],
                                       json: [String: Any]? = nil) async throws -> T {
        var comps = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: req)
        } catch {
            throw APIError.network(error)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.server("No response from server") }
        let message = (try? Self.decoder.decode(ErrorBody.self, from: data))?.error
        if http.statusCode == 401 {
            throw token == nil ? APIError.server(message ?? "Unauthorized") : APIError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(message ?? "Server error (\(http.statusCode))")
        }
        return try Self.decoder.decode(T.self, from: data)
    }

    // MARK: Endpoints

    struct PairResponse: Decodable { let deviceId: String; let token: String }
    func pair(code: String, deviceName: String) async throws -> PairResponse {
        try await request("POST", "/v1/pair", json: ["code": code, "device_name": deviceName])
    }

    func today(date: String) async throws -> TodayResponse {
        try await request("GET", "/v1/today", query: [URLQueryItem(name: "date", value: date)])
    }

    private struct TodosBody: Decodable { let todos: [Todo] }
    private struct TodoBody: Decodable { let todo: Todo }
    private struct UpdateBody: Decodable { let update: LiveUpdate }

    func todos() async throws -> [Todo] {
        let body: TodosBody = try await request("GET", "/v1/todos")
        return body.todos
    }

    func createTodo(_ fields: [String: Any]) async throws -> Todo {
        let body: TodoBody = try await request("POST", "/v1/todos", json: fields)
        return body.todo
    }

    func updateTodo(id: String, _ fields: [String: Any]) async throws -> Todo {
        let body: TodoBody = try await request("PATCH", "/v1/todos/\(id)", json: fields)
        return body.todo
    }

    func deleteTodo(id: String) async throws {
        let _: OK = try await request("DELETE", "/v1/todos/\(id)")
    }

    func markRead(updateId: String) async throws -> LiveUpdate {
        let body: UpdateBody = try await request("POST", "/v1/updates/\(updateId)/read")
        return body.update
    }

    struct DeviceInfo: Decodable { let deviceId: String; let name: String; let pushEnabledOnServer: Bool; let timezone: String }
    func device() async throws -> DeviceInfo {
        try await request("GET", "/v1/device")
    }

    struct PushTokenResponse: Decodable { let ok: Bool; let pushEnabledOnServer: Bool }
    func setPushToken(_ hex: String) async throws -> PushTokenResponse {
        try await request("PUT", "/v1/device/push-token", json: ["apns_token": hex])
    }

    func unpair() async throws {
        let _: OK = try await request("DELETE", "/v1/device")
    }
}
