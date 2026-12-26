import Foundation

/// Refuses redirects so the device key is only ever sent to your bridge.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Pairing with a code also refuses redirects, so the code only ever goes to your bridge.
private let pairingSession = URLSession(configuration: .ephemeral, delegate: NoRedirectDelegate(), delegateQueue: nil)

/// Everything the native app does with the bridge (same endpoints as the web app, Bearer key).
struct AppAPI: Sendable {
    let creds: Credentials

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    private struct ErrorBody: Decodable { let error: String }
    struct OK: Decodable { let ok: Bool? }

    func send<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> T {
        // A "?…" inside `path` is a query, not part of the path (appending(path:) would escape it into a 404).
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var comps = URLComponents(url: creds.serverURL.appending(path: parts[0]), resolvingAgainstBaseURL: false)!
        var items = parts.count > 1 ? (URLComponents(string: "?" + parts[1])?.queryItems ?? []) : []
        items += query.map { URLQueryItem(name: $0.key, value: $0.value) }
        if !items.isEmpty { comps.queryItems = items }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await Self.session.data(for: req) } catch { throw WatchAPIError.network(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw WatchAPIError.unauthorized }
        // A bridge error (5xx) is a problem on its side, not a refusal of this request: treat it like no connection, so queued items are kept.
        if status >= 500 { throw WatchAPIError.network(URLError(.badServerResponse)) }
        guard (200..<300).contains(status) else {
            throw WatchAPIError.server((try? WatchAPI.decoder.decode(ErrorBody.self, from: data))?.error ?? "Something went wrong (\(status))")
        }
        return try WatchAPI.decoder.decode(T.self, from: data)
    }

    private static func iso(_ d: Date?) -> Any { d.map { $0.ISO8601Format() } ?? NSNull() }

    // MARK: Read

    func today() async throws -> TodayData { try await send("GET", "/v1/today", query: ["date": Fmt.localDate()]) }

    private struct Todos: Decodable { let todos: Lossy<TodoItem> }
    func todos() async throws -> [TodoItem] { (try await send("GET", "/v1/todos") as Todos).todos.items }

    private struct Rides: Decodable { let actions: Lossy<RideItem> }
    func rides() async throws -> [RideItem] { (try await send("GET", "/v1/actions") as Rides).actions.items }

    private struct Notes: Decodable { let notes: Lossy<NoteItem> }
    func notes() async throws -> [NoteItem] { (try await send("GET", "/v1/notes") as Notes).notes.items }

    func week(start: String) async throws -> WeekData { try await send("GET", "/v1/week", query: ["start": start]) }

    func settings() async throws -> AppSettings { try await send("GET", "/v1/settings") }

    private struct Devices: Decodable { let devices: Lossy<PairedDevice> }
    func devices() async throws -> [PairedDevice] { (try await send("GET", "/v1/devices") as Devices).devices.items }

    struct StatusResponse: Decodable { let current: StatusItem?; let recent: Lossy<StatusItem> }
    func status() async throws -> StatusResponse { try await send("GET", "/v1/status") }

    // MARK: To-dos

    private struct TodoBody: Decodable { let todo: TodoItem }
    /// `requestId` makes a retry safe: sending the same one again returns the first to-do instead of a copy.
    func createTodo(title: String, notes: String? = nil, due: Date? = nil, priority: PriorityLevel = .normal, requestId: String? = nil) async throws -> TodoItem {
        var body: [String: Any] = ["title": title, "priority": priority.rawValue]
        if let requestId { body["request_id"] = requestId }
        if let notes, !notes.isEmpty { body["notes"] = notes }
        if let due { body["due_at"] = due.ISO8601Format() }
        return (try await send("POST", "/v1/todos", body: body) as TodoBody).todo
    }

    func updateTodo(_ id: String, title: String? = nil, notes: String?? = nil, due: Date?? = nil, priority: PriorityLevel? = nil,
                    done: Bool? = nil, snoozedUntil: Date?? = nil) async throws -> TodoItem {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let notes { body["notes"] = notes.map { $0 as Any } ?? NSNull() }
        if let due { body["due_at"] = Self.iso(due) }
        if let priority { body["priority"] = priority.rawValue }
        if let done { body["done"] = done }
        if let snoozedUntil { body["snoozed_until"] = Self.iso(snoozedUntil) }
        return (try await send("PATCH", "/v1/todos/\(id)", body: body) as TodoBody).todo
    }

    func deleteTodo(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/todos/\(id)") }

    // MARK: Updates

    private struct UpdateBody: Decodable {}
    func update(_ id: String, _ action: String) async throws { let _: UpdateBody = try await send("POST", "/v1/updates/\(id)/\(action)") }
    func markAllRead() async throws { let _: UpdateBody = try await send("POST", "/v1/updates/read-all") }

    // MARK: Notes + rides

    private struct NoteBody: Decodable { let note: NoteItem }
    func createNote(_ text: String, due: Date?, requestId: String? = nil) async throws -> NoteItem {
        var body: [String: Any] = ["text": text, "request_id": requestId ?? "note-\(UUID().uuidString)"]
        if let due { body["due_at"] = due.ISO8601Format() }
        return (try await send("POST", "/v1/notes", body: body) as NoteBody).note
    }

    func deleteNote(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/notes/\(id)") }

    private struct RideBody: Decodable { let action: RideItem }
    func getMeHome(pickup: (lat: Double, lon: Double, accuracy: Double)?) async throws -> RideItem {
        var body: [String: Any] = ["type": "ride_home", "request_id": "ride-\(UUID().uuidString)"]
        if let p = pickup { body["pickup"] = ["lat": p.lat, "lon": p.lon, "accuracy_m": p.accuracy] }
        return (try await send("POST", "/v1/actions", body: body) as RideBody).action
    }

    /// "I'm running late" for an event: Instinct decides who to tell (it may draft a message for you to send).
    func runningLate(note: String) async throws -> RideItem {
        (try await send("POST", "/v1/actions", body: ["type": "running_late", "note": note, "request_id": "late-\(UUID().uuidString)"]) as RideBody).action
    }

    func cancelRide(_ id: String) async throws -> RideItem { (try await send("POST", "/v1/actions/\(id)/cancel") as RideBody).action }

    /// Tells the bridge which accent colour this phone uses, so the watch can match it.
    func saveTheme(accent: String, custom: String) async throws { let _: OK = try await send("PUT", "/v1/theme", body: ["accent": accent, "custom": custom]) }

    // MARK: Waiting on you + Tell me when

    private struct Asks: Decodable { let asks: Lossy<AskItem> }
    func asks() async throws -> [AskItem] { (try await send("GET", "/v1/asks") as Asks).asks.items }

    private struct AskBody: Decodable { let ask: AskItem }
    /// `choice` is a button label (or send / revise / discard for a draft); `subject`/`body` only when you edited a draft.
    func answerAsk(_ id: String, choice: String?, text: String? = nil, subject: String? = nil, body: String? = nil) async throws -> AskItem {
        var b: [String: Any] = [:]
        if let choice { b["choice"] = choice }
        if let text, !text.isEmpty { b["text"] = text }
        if let subject { b["subject"] = subject }
        if let body { b["body"] = body }
        return (try await send("POST", "/v1/asks/\(id)/answer", body: b) as AskBody).ask
    }
    func askLater(_ id: String) async throws -> AskItem { (try await send("POST", "/v1/asks/\(id)/later", body: [:]) as AskBody).ask }

    private struct Alerts: Decodable { let alerts: Lossy<WatchAlert> }
    func alerts() async throws -> [WatchAlert] { (try await send("GET", "/v1/alerts") as Alerts).alerts.items }
    private struct AlertBody: Decodable { let alert: WatchAlert }
    func createAlert(_ text: String) async throws -> WatchAlert { (try await send("POST", "/v1/alerts", body: ["text": text]) as AlertBody).alert }
    func cancelAlert(_ id: String) async throws -> WatchAlert { (try await send("POST", "/v1/alerts/\(id)/cancel") as AlertBody).alert }

    // MARK: Places on the map

    private struct MapPlaces: Decodable { let places: Lossy<MapPlaceItem> }
    func mapPlaces() async throws -> [MapPlaceItem] { (try await send("GET", "/v1/map-places") as MapPlaces).places.items }

    private struct MapPlaceBody: Decodable { let place: MapPlaceItem }
    func saveMapPlace(_ body: [String: Any]) async throws -> MapPlaceItem { (try await send("POST", "/v1/map-places", body: body) as MapPlaceBody).place }
    func updateMapPlace(_ id: String, _ body: [String: Any]) async throws -> MapPlaceItem {
        (try await send("PATCH", "/v1/map-places/\(id)", body: body) as MapPlaceBody).place
    }
    func deleteMapPlace(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/map-places/\(id)") }

    func keepMapPlace(_ id: String) async throws -> MapPlaceItem { (try await send("POST", "/v1/map-places/\(id)/keep") as MapPlaceBody).place }

    private struct Legs: Decodable {}
    /// Today's legs with real travel times, so Instinct's leave-by times match Apple Maps.
    func uploadTravelLegs(date: String, legs: [[String: Any]]) async throws {
        let _: Legs = try await send("PUT", "/v1/travel-legs", body: ["date": date, "legs": legs])
    }

    func conditions(lat: Double, lon: Double) async throws -> Conditions {
        try await send("GET", "/v1/conditions", query: ["lat": String(format: "%.2f", lat), "lon": String(format: "%.2f", lon)])
    }

    // MARK: Austin MetroRail

    func railStations() async throws -> RailLine { try await send("GET", "/v1/transit/rail") }

    func railBoard(_ slug: String, direction: String?, limit: Int) async throws -> RailBoard {
        var q = ["limit": String(limit)]
        if let direction { q["direction"] = direction }
        return try await send("GET", "/v1/transit/rail/\(slug)", query: q)
    }

    func railDay(_ slug: String, date: String) async throws -> RailDay {
        try await send("GET", "/v1/transit/rail/\(slug)/schedule", query: ["date": date])
    }

    /// Ask Instinct for a ride to a place (like Get me home, but anywhere).
    func rideTo(label: String, lat: Double, lon: Double, address: String?, pickup: (lat: Double, lon: Double, accuracy: Double)?) async throws -> RideItem {
        var dest: [String: Any] = ["label": String(label.prefix(120)), "lat": lat, "lon": lon]
        if let address { dest["address"] = String(address.prefix(200)) }
        var body: [String: Any] = ["type": "ride_to", "destination": dest]
        if let p = pickup { body["pickup"] = ["lat": p.lat, "lon": p.lon, "accuracy_m": p.accuracy] }
        return (try await send("POST", "/v1/actions", body: body) as RideBody).action
    }

    // MARK: Live Activity studio

    private struct Presets: Decodable { let presets: Lossy<LivePresetItem> }
    func livePresets() async throws -> [LivePresetItem] { (try await send("GET", "/v1/live-activity-presets") as Presets).presets.items }

    private struct LiveBody: Decodable { let liveActivity: AgentLiveActivity }
    /// Starts one you built. It reaches the Lock Screen when the app next syncs (right away, since the app is open).
    func createLiveActivity(_ body: [String: Any]) async throws -> AgentLiveActivity {
        (try await send("POST", "/v1/live-activities", body: body) as LiveBody).liveActivity
    }
    private struct EditedLive: Decodable { let liveActivity: AgentLiveActivity }
    func updateLiveActivity(_ id: String, _ body: [String: Any]) async throws -> AgentLiveActivity {
        (try await send("PATCH", "/v1/live-activities/\(id)", body: body) as EditedLive).liveActivity
    }
    func endLiveActivity(_ id: String) async throws { let _: OK = try await send("POST", "/v1/live-activities/\(id)/end", body: [:]) }

    func saveLivePreset(_ body: [String: Any]) async throws { let _: OK = try await send("POST", "/v1/live-activity-presets", body: body) }
    func deleteLivePreset(_ name: String) async throws { let _: OK = try await send("DELETE", "/v1/live-activity-presets/\(name)") }

    // MARK: Live Activities from your agent

    private struct LiveActivityBody: Decodable {}
    func liveActivityShown(_ id: String) async throws { let _: LiveActivityBody = try await send("POST", "/v1/live-activities/\(id)/shown") }
    func dismissLiveActivity(_ id: String) async throws { let _: LiveActivityBody = try await send("POST", "/v1/live-activities/\(id)/dismiss") }

    /// Tells the bridge which ones went up on this phone and which you swiped away. Best effort:
    /// a dismiss that doesn't get through is sent again on the next sync.
    func report(_ r: AgentActivitySyncResult) async {
        for id in r.started { try? await liveActivityShown(id) }
        for id in r.userDismissed { try? await dismissLiveActivity(id) }
    }

    // MARK: Settings + devices

    func saveSettings(_ body: [String: Any]) async throws -> AppSettings { try await send("PUT", "/v1/settings", body: body) }

    func removeDevice(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/devices/\(id)") }

    struct Lookup: Decodable { let deviceName: String; let requestedAt: Date }
    func lookupPairing(_ code: String) async throws -> Lookup { try await send("POST", "/v1/watch/pair/lookup", body: ["code": code]) }

    private struct Approved: Decodable { let deviceName: String }
    func approvePairing(_ code: String) async throws -> String {
        (try await send("POST", "/v1/watch/pair/approve", body: ["code": code]) as Approved).deviceName
    }

    func unpair() async throws { let _: OK = try await send("DELETE", "/v1/device") }
}

extension WatchAPI {
    /// Pair with a one-time code from `npm run pair` (for when you don't use the web app).
    struct DirectPair: Decodable { let deviceId: String; let token: String }
    static func pairWithCode(_ code: String, name: String) async throws -> Credentials {
        var req = URLRequest(url: Config.server.appending(path: "/v1/pair"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "device_name": name])
        let (data, response) = try await pairingSession.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 201 else {
            struct E: Decodable { let error: String }
            throw WatchAPIError.server((try? decoder.decode(E.self, from: data))?.error ?? "Pairing failed (\(status))")
        }
        let r = try decoder.decode(DirectPair.self, from: data)
        return Credentials(serverURL: Config.server, token: r.token, deviceId: r.deviceId)
    }
}
