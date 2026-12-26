import Foundation

// What the watch reads beyond the glance: questions waiting on you, updates, projects and trains.
// Lenient decoding everywhere: a field an older bridge doesn't send just stays empty.

struct WAsk: Decodable, Identifiable, Hashable {
    struct Draft: Decodable, Hashable { var channel: String?; var to: String?; var subject: String?; var body: String? }
    let id: String
    var kind: String
    var title: String
    var body: String?
    var options: [String]?
    var draft: Draft?
    var state: String
    var priority: String? = nil
    var snoozedUntil: Date? = nil
    var createdAt: Date? = nil

    var isPending: Bool { state == "pending" && (snoozedUntil.map { $0 <= .now } ?? true) }
    var symbol: String { kind == "approval" ? "checkmark.shield" : kind == "draft" ? "envelope" : "questionmark.bubble" }
    var kindLabel: String { kind == "approval" ? "Needs your OK" : kind == "draft" ? "Draft to send" : "Question" }
}

struct WUpdate: Decodable, Identifiable, Hashable {
    let id: String
    var kind: String?
    var title: String
    var body: String?
    var priority: String?
    var createdAt: Date?
    var read: Bool?
}

struct WProject: Decodable, Identifiable, Hashable {
    let id: String
    var title: String
    var nextStep: String?
    var waitingOn: String?
    var state: String
    var displayState: String?
    var open: Bool?
    var updatedAt: Date?

    var shown: String { displayState ?? state }
    var label: String {
        switch shown {
        case "needs_you": "Needs your answer"
        case "waiting": "Waiting on someone"
        case "finished": "Finished"
        case "failed": "Couldn't finish"
        case "cancelled": "Cancelled"
        default: "Working"
        }
    }
    var symbol: String {
        switch shown {
        case "needs_you": "questionmark.bubble.fill"
        case "waiting": "hourglass"
        case "finished": "checkmark.seal.fill"
        case "failed": "exclamationmark.triangle.fill"
        case "cancelled": "xmark.circle"
        default: "gearshape.2"
        }
    }
    var isOpen: Bool { open ?? !["finished", "failed", "cancelled"].contains(state) }
}

struct WStation: Decodable, Identifiable, Hashable {
    var id: String
    var slug: String
    var name: String
    var lat: Double
    var lon: Double
}

struct WDeparture: Decodable, Identifiable, Hashable {
    var tripId: String
    var headsign: String?
    var direction: String
    var expected: Date
    var delayS: Int?
    var live: Bool?
    var minutesAway: Int?
    var id: String { tripId }
}

extension WatchAPI {
    private struct Asks: Decodable { let asks: Lossy<WAsk> }
    private struct AskBody: Decodable { let ask: WAsk }
    private struct Updates: Decodable { let updates: Lossy<WUpdate> }
    private struct Projects: Decodable { let projects: Lossy<WProject> }
    private struct Line: Decodable { let stations: Lossy<WStation> }
    private struct Board: Decodable { let departures: Lossy<WDeparture> }
    private struct Created: Decodable {}

    func asks() async throws -> [WAsk] { (try await send("GET", "/v1/asks").0 as Asks).asks.items }
    func answer(_ id: String, choice: String?, text: String? = nil) async throws -> WAsk {
        var b: [String: Any] = [:]
        if let choice { b["choice"] = choice }
        if let text, !text.isEmpty { b["text"] = text }
        return (try await send("POST", "/v1/asks/\(id)/answer", b).0 as AskBody).ask
    }
    func later(_ id: String) async throws { let _: (AskBody, Int) = try await send("POST", "/v1/asks/\(id)/later", [:]) }

    func updates() async throws -> [WUpdate] { (try await send("GET", "/v1/today").0 as Updates).updates.items }
    func markRead(_ id: String) async throws { let _: (Created, Int) = try await send("POST", "/v1/updates/\(id)/read") }

    func projects() async throws -> [WProject] { (try await send("GET", "/v1/projects").0 as Projects).projects.items }

    /// A to-do or a note, with an id so a retry on a flaky watch connection can't add it twice.
    func capture(_ text: String, asNote: Bool, requestId: String) async throws {
        let body: [String: Any] = asNote ? ["text": text, "request_id": requestId] : ["title": text, "request_id": requestId]
        let _: (Created, Int) = try await send("POST", asNote ? "/v1/notes" : "/v1/todos", body)
    }

    func stations() async throws -> [WStation] { (try await send("GET", "/v1/transit/rail").0 as Line).stations.items }
    func departures(_ slug: String) async throws -> [WDeparture] {
        (try await send("GET", "/v1/transit/rail/\(slug)?limit=6").0 as Board).departures.items
    }
}
