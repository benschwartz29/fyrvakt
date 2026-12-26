import Foundation

/// Things shared from the share sheet. Each one is written to the app group first, then uploaded.
/// One that couldn't upload (offline, timed out) is retried later by the app with the same request id,
/// so the bridge never gets it twice.
enum CaptureOutbox {
    struct File: Codable {
        var filename: String
        var mime: String
        /// Name of the copy inside the outbox folder.
        var stored: String
    }

    struct Item: Codable, Identifiable {
        /// Also the request id sent to the bridge.
        var id: String
        var kind: String
        var request: String?
        var requestVia: String
        var title: String?
        var sourceURL: String?
        var text: String?
        var files: [File]
        var capturedAt: Date
        var attempts = 0
    }

    enum Outcome { case sent, queued, refused(String) }

    static let maxFileBytes = 8 * 1024 * 1024
    static let maxTotalBytes = 10 * 1024 * 1024

    private static var dir: URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Config.appGroup) else { return nil }
        let d = base.appending(path: "capture-outbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Saves the share (files copied in) and returns it, ready to send.
    static func save(_ item: Item, data: [(File, Data)]) throws -> Item {
        guard let dir else { throw WatchAPIError.server("Fyrvakt's shared storage isn't available.") }
        for (f, d) in data { try d.write(to: dir.appending(path: f.stored), options: .completeFileProtectionUntilFirstUserAuthentication) }
        try JSONEncoder().encode(item).write(to: dir.appending(path: "\(item.id).json"), options: .atomic)
        return item
    }

    static func pending() -> [Item] {
        guard let dir, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path()) else { return [] }
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { try? JSONDecoder().decode(Item.self, from: Data(contentsOf: dir.appending(path: $0))) }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    private static func remove(_ item: Item) {
        guard let dir else { return }
        for f in item.files { try? FileManager.default.removeItem(at: dir.appending(path: f.stored)) }
        try? FileManager.default.removeItem(at: dir.appending(path: "\(item.id).json"))
    }

    /// Sends one. Kept for a retry if the network or bridge failed; dropped if the bridge refused it.
    @discardableResult
    static func send(_ item: Item) async -> Outcome {
        guard let creds = CredentialStore.load(), let dir else { return .queued }
        var body: [String: Any] = [
            "request_id": item.id, "kind": item.kind, "request_via": item.requestVia,
            "captured_at": item.capturedAt.ISO8601Format(),
        ]
        if let r = item.request, !r.isEmpty { body["request"] = r }
        if let t = item.title { body["title"] = t }
        if let u = item.sourceURL { body["source_url"] = u }
        if let t = item.text { body["text"] = t }
        var files: [[String: Any]] = []
        for f in item.files {
            guard let d = try? Data(contentsOf: dir.appending(path: f.stored)) else { continue }
            files.append(["filename": f.filename, "mime": f.mime, "data_base64": d.base64EncodedString()])
        }
        body["files"] = files
        var req = URLRequest(url: creds.serverURL.appending(path: "/v1/captures"))
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, res) = try await session.data(for: req)
            let status = (res as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { remove(item); return .sent }
            if status >= 500 || status == 401 || status == 429 || status == 0 { return bump(item) }
            // Refused for good (too big, deleted on purpose, bad file): don't retry forever.
            remove(item)
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            return .refused(msg ?? "The bridge didn't accept it (\(status)).")
        } catch {
            return bump(item)
        }
    }

    private static func bump(_ item: Item) -> Outcome {
        var i = item
        i.attempts += 1
        // A share that still won't go after many tries over days is dropped rather than kept forever.
        if i.attempts > 30 { remove(i); return .refused("Gave up after many tries.") }
        if let dir { try? JSONEncoder().encode(i).write(to: dir.appending(path: "\(i.id).json"), options: .atomic) }
        return .queued
    }

    private static var flushing = false

    /// Retries everything still waiting (the app calls this on refresh).
    @MainActor
    static func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        for item in pending() { await send(item) }
    }

    /// Refuses redirects, so the device key only ever goes to your bridge.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()
}
