import Foundation

enum WatchAPIError: LocalizedError {
    case unauthorized, expired, insecure, server(String), network(Error)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "This watch was unpaired."
        case .expired: "The code expired."
        case .insecure: "The bridge must use https."
        case .server(let m): m
        case .network: "Can't reach Fyrvakt. Check Wi-Fi or your iPhone connection."
        }
    }
}

/// Refuses redirects so the watch's key is only ever sent to the bridge.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct WatchAPI: Sendable {
    let base: URL
    let token: String?

    init(base: URL, token: String? = nil) {
        self.base = base
        self.token = token
    }

    init(_ creds: Credentials) { self.init(base: creds.serverURL, token: creds.token) }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(s)"))
        }
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static func validate(_ raw: String) throws -> URL {
        guard let u = URLComponents(string: raw.trimmingCharacters(in: .whitespaces)), let host = u.host, let url = u.url else {
            throw WatchAPIError.insecure
        }
        #if DEBUG
        let localOK = u.scheme == "http" && (host == "localhost" || host == "127.0.0.1")
        #else
        let localOK = false
        #endif
        guard u.scheme == "https" || localOK else { throw WatchAPIError.insecure }
        return url
    }

    private struct ErrorBody: Decodable { let error: String }

    func send<T: Decodable>(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> (T, Int) {
        // A query ("?limit=6") must not be escaped into the path.
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var comps = URLComponents(url: base.appending(path: parts[0]), resolvingAgainstBaseURL: false)!
        if parts.count == 2 { comps.percentEncodedQuery = parts[1] }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await Self.session.data(for: req) } catch { throw WatchAPIError.network(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && token != nil { throw WatchAPIError.unauthorized }
        if status == 410 { throw WatchAPIError.expired }
        guard (200..<300).contains(status) else {
            throw WatchAPIError.server((try? Self.decoder.decode(ErrorBody.self, from: data))?.error ?? "Server error (\(status))")
        }
        return (try Self.decoder.decode(T.self, from: data), status)
    }

    // MARK: Pairing

    struct PairStart: Decodable { let code: String; let pollSecret: String; let expiresAt: Date; let intervalSeconds: Int }
    func startPairing(deviceName: String) async throws -> PairStart {
        try await send("POST", "/v1/watch/pair/start", ["device_name": deviceName]).0
    }

    struct PollResult: Decodable { let status: String; let deviceId: String?; let token: String? }
    func poll(secret: String) async throws -> PollResult {
        try await send("POST", "/v1/watch/pair/poll", ["poll_secret": secret]).0
    }

    // MARK: Data

    func glance() async throws -> Glance { try await send("GET", "/v1/glance").0 }

    private struct TodoBody: Decodable { let todo: Todo }
    func setDone(_ id: String, _ done: Bool) async throws -> Todo {
        let r: TodoBody = try await send("PATCH", "/v1/todos/\(id)", ["done": done]).0
        return r.todo
    }

    /// Hides a to-do until a time (nil brings it back now).
    func snooze(_ id: String, until: Date?) async throws -> Todo {
        let r: TodoBody = try await send("PATCH", "/v1/todos/\(id)", ["snoozed_until": until.map { $0.ISO8601Format() } ?? NSNull()]).0
        return r.todo
    }

    private struct ActionBody: Decodable { let action: RideAction }
    func getMeHome() async throws -> RideAction {
        let r: ActionBody = try await send("POST", "/v1/actions", ["type": "ride_home", "request_id": "watch-ride-\(UUID().uuidString)"]).0
        return r.action
    }

    func cancel(_ actionId: String) async throws -> RideAction {
        let r: ActionBody = try await send("POST", "/v1/actions/\(actionId)/cancel").0
        return r.action
    }

    private struct OK: Decodable { let ok: Bool }
    func unpair() async throws { let _: (OK, Int) = try await send("DELETE", "/v1/device") }
}
