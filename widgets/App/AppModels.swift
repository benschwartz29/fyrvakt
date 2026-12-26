import CoreLocation
import Foundation
import SwiftUI

// Full models for the native app (the shared `Glance` models stay small for widgets/watch).
// Every decoder is tolerant: one odd field from the agent never blanks a whole screen.

private extension KeyedDecodingContainer {
    func opt<T: Decodable>(_ t: T.Type, _ k: Key) -> T? { (try? decodeIfPresent(T.self, forKey: k)) ?? nil }
    func or<T: Decodable>(_ t: T.Type, _ k: Key, _ d: T) -> T { opt(T.self, k) ?? d }
}

enum PriorityLevel: String, CaseIterable, Identifiable {
    case low, normal, high, urgent
    var id: Self { self }
    var label: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .low: .secondary
        case .normal: Theme.accent
        case .high: .orange
        case .urgent: .red
        }
    }
    init(_ raw: String) { self = PriorityLevel(rawValue: raw) ?? .normal }
}

struct TodoItem: Decodable, Identifiable, Hashable {
    let id: String
    var title: String
    var notes: String?
    var dueAt: Date?
    var priority: String
    var source: String
    var done: Bool
    var completedAt: Date?
    var createdAt: Date?
    var snoozedUntil: Date?
    /// Only the date is known, or it's submitted and not confirmed: never shown as late.
    var noLateLabel = false
    var assignment: TodoAssignmentInfo?

    enum CodingKeys: String, CodingKey { case id, title, notes, dueAt, priority, source, done, completedAt, createdAt, snoozedUntil, noLateLabel, assignment }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.or(String.self, .title, "Untitled")
        notes = c.opt(String.self, .notes)
        dueAt = c.opt(Date.self, .dueAt)
        priority = c.or(String.self, .priority, "normal")
        source = c.or(String.self, .source, "agent")
        done = c.or(Bool.self, .done, false)
        completedAt = c.opt(Date.self, .completedAt)
        createdAt = c.opt(Date.self, .createdAt)
        snoozedUntil = c.opt(Date.self, .snoozedUntil)
        noLateLabel = c.or(Bool.self, .noLateLabel, false)
        assignment = c.opt(TodoAssignmentInfo.self, .assignment)
    }

    /// A to-do made on this device while offline; it gets a real id once it's sent.
    init(localId: String, title: String, dueAt: Date?, priority: PriorityLevel, createdAt: Date) {
        id = localId
        self.title = title
        notes = nil
        self.dueAt = dueAt
        self.priority = priority.rawValue
        source = "user"
        done = false
        completedAt = nil
        self.createdAt = createdAt
        snoozedUntil = nil
    }

    var isLocal: Bool { id.hasPrefix("local-") }
    var level: PriorityLevel { PriorityLevel(priority) }
    var fromAgent: Bool { source == "agent" }
    func isSnoozed(_ now: Date = .now) -> Bool { snoozedUntil.map { $0 > now } ?? false }
    func isOverdue(_ now: Date = .now) -> Bool { !done && !noLateLabel && (dueAt.map { $0 < now } ?? false) }
    /// The deadline only has a date: show the day, never a made-up time.
    var dueTimeUnknown: Bool { assignment?.dueTimeKnown == false }
}

struct TodoAssignmentInfo: Decodable, Hashable {
    var course: String
    var dueTimeKnown: Bool
    var completion: String
}

struct EventItem: Decodable, Identifiable, Hashable {
    var title: String
    var start: Date?
    var end: Date?
    var allDay: Bool
    var location: String?
    var notes: String?
    var leaveBy: Date?
    var category: String?
    var lat: Double?
    var lon: Double?
    var itemId: String?
    var revision = 0
    var endIsPlaceholder = false
    var dateOnly = false
    var travelMinutes: Int?
    var travelSource: String?
    var bufferMinutes: Int?
    var editedByUserAt: Date?
    var conflict: ScheduleConflict?

    var id: String { "\(title)|\(start?.timeIntervalSince1970 ?? 0)|\(end?.timeIntervalSince1970 ?? 0)" }

    enum CodingKeys: String, CodingKey {
        case title, start, end, allDay, location, notes, leaveBy, category, lat, lon
        case itemId = "id", revision, endIsPlaceholder, dateOnly, travelMinutes, travelSource, bufferMinutes, editedByUserAt, conflict
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = c.or(String.self, .title, "Untitled")
        start = c.opt(Date.self, .start)
        end = c.opt(Date.self, .end)
        allDay = c.or(Bool.self, .allDay, false)
        location = c.opt(String.self, .location)
        notes = c.opt(String.self, .notes)
        leaveBy = c.opt(Date.self, .leaveBy)
        category = c.opt(String.self, .category)
        lat = c.opt(Double.self, .lat)
        lon = c.opt(Double.self, .lon)
        itemId = c.opt(String.self, .itemId)
        revision = c.or(Int.self, .revision, 0)
        endIsPlaceholder = c.or(Bool.self, .endIsPlaceholder, false)
        dateOnly = c.or(Bool.self, .dateOnly, false)
        travelMinutes = c.opt(Int.self, .travelMinutes)
        travelSource = c.opt(String.self, .travelSource)
        bufferMinutes = c.opt(Int.self, .bufferMinutes)
        editedByUserAt = c.opt(Date.self, .editedByUserAt)
        conflict = c.opt(ScheduleConflict.self, .conflict)
    }

    var effectiveEnd: Date? { end ?? start.map { $0.addingTimeInterval(3600) } }
    func isPast(_ now: Date) -> Bool { !allDay && (effectiveEnd.map { $0 < now } ?? false) }
    func isHappening(_ now: Date) -> Bool { !allDay && start.map { $0 <= now } == true && (effectiveEnd.map { now < $0 } ?? false) }

    enum Kind: String { case `class`, shift, gig, other }
    var kind: Kind { Kind(rawValue: category ?? "") ?? .other }
    var kindLabel: String? { kind == .other ? nil : kind.rawValue.capitalized }
}

extension EventItem.Kind {
    var color: Color {
        switch self {
        case .class: .blue
        case .shift: .orange
        case .gig: .purple
        case .other: .gray
        }
    }
}

struct UpdateItem: Decodable, Identifiable, Hashable {
    let id: String
    var kind: String
    var title: String
    var body: String?
    var priority: String
    var url: URL?
    var createdAt: Date
    var expiresAt: Date?
    var read: Bool
    var dismissed: Bool

    enum CodingKeys: String, CodingKey { case id, kind, title, body, priority, url, createdAt, expiresAt, read, dismissed }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.or(String.self, .kind, "info")
        title = c.or(String.self, .title, "Update")
        body = c.opt(String.self, .body)
        priority = c.or(String.self, .priority, "normal")
        // Only web links; anything else from the agent is ignored.
        url = c.opt(URL.self, .url).flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        createdAt = c.or(Date.self, .createdAt, .now)
        expiresAt = c.opt(Date.self, .expiresAt)
        read = c.or(Bool.self, .read, false)
        dismissed = c.or(Bool.self, .dismissed, false)
    }

    var level: PriorityLevel { PriorityLevel(priority) }
    var symbol: String {
        switch kind {
        case "briefing": "sun.max.fill"
        case "reminder": "bell.fill"
        case "alert": "exclamationmark.triangle.fill"
        case "schedule": "calendar"
        case "travel": "car.fill"
        case "weather": "cloud.sun.fill"
        case "email": "envelope.fill"
        case "message": "message.fill"
        case "news": "newspaper.fill"
        case "finance": "dollarsign.circle.fill"
        case "health": "heart.fill"
        default: "light.beacon.max"
        }
    }
}

struct StatusItem: Decodable, Hashable {
    var state: String
    var label: String
    var detail: String?
    var updatedAt: Date

    enum CodingKeys: String, CodingKey { case state, label, detail, updatedAt }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        state = c.or(String.self, .state, "idle")
        label = c.or(String.self, .label, "")
        detail = c.opt(String.self, .detail)
        updatedAt = c.or(Date.self, .updatedAt, .distantPast)
    }
    func isStale(_ now: Date = .now) -> Bool { now.timeIntervalSince(updatedAt) > 600 }
}

struct TodayData: Decodable {
    var date: String
    var headline: String?
    var summary: String?
    var schedule: [EventItem]
    var updatedAt: Date?
    var updates: [UpdateItem]
    var agentStatus: StatusItem?

    enum CodingKeys: String, CodingKey { case date, headline, summary, schedule, updatedAt, updates, agentStatus }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        date = c.or(String.self, .date, "")
        headline = c.opt(String.self, .headline)
        summary = c.opt(String.self, .summary)
        schedule = c.opt(Lossy<EventItem>.self, .schedule)?.items ?? []
        updatedAt = c.opt(Date.self, .updatedAt)
        updates = c.opt(Lossy<UpdateItem>.self, .updates)?.items ?? []
        agentStatus = c.opt(StatusItem.self, .agentStatus)
    }
}

struct DayData: Decodable, Identifiable {
    var date: String
    var schedule: [EventItem]
    var id: String { date }
    enum CodingKeys: String, CodingKey { case date, schedule }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        date = c.or(String.self, .date, "")
        schedule = c.opt(Lossy<EventItem>.self, .schedule)?.items ?? []
    }
}

struct WeekData: Decodable {
    var start: String
    var days: [DayData]
    var next: String?
    var prev: String?
    enum CodingKeys: String, CodingKey { case start, days, next, prev }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        start = c.or(String.self, .start, "")
        days = c.opt(Lossy<DayData>.self, .days)?.items ?? []
        next = c.opt(String.self, .next)
        prev = c.opt(String.self, .prev)
    }
}

struct NoteItem: Decodable, Identifiable, Hashable {
    let id: String
    var text: String
    var dueAt: Date?
    var createdAt: Date
    var handled: Bool
    enum CodingKeys: String, CodingKey { case id, text, dueAt, createdAt, handled }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = c.or(String.self, .text, "")
        dueAt = c.opt(Date.self, .dueAt)
        createdAt = c.or(Date.self, .createdAt, .now)
        handled = c.or(Bool.self, .handled, false)
    }
}

struct RideItem: Decodable, Identifiable, Hashable {
    let id: String
    var type: String
    var status: String
    var open: Bool
    var note: String?
    var createdAt: Date
    var updatedAt: Date
    var sharedPickup: Bool
    var error: String?
    var agentSeenAt: Date?
    var history: [RequestStage] = []

    enum CodingKeys: String, CodingKey { case id, type, status, open, note, createdAt, updatedAt, pickup, error, agentSeenAt, history }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = c.or(String.self, .type, "ride_home")
        status = c.or(String.self, .status, "pending")
        open = c.or(Bool.self, .open, false)
        note = c.opt(String.self, .note)
        createdAt = c.or(Date.self, .createdAt, .now)
        updatedAt = c.or(Date.self, .updatedAt, .now)
        sharedPickup = (try? c.decodeNil(forKey: .pickup)) == false && c.contains(.pickup)
        error = c.opt(String.self, .error)
        agentSeenAt = c.opt(Date.self, .agentSeenAt)
        history = c.opt(Lossy<RequestStage>.self, .history)?.items ?? []
    }

    var label: String {
        switch status {
        case "pending": "Request sent"
        case "acknowledged": "Your agent got your request"
        case "in_progress": "On it"
        case "waiting": "Waiting on someone else"
        case "done": "Done"
        case "cancelled": "Cancelled"
        case "failed": "Couldn't complete"
        default: status.capitalized
        }
    }
}

struct HomePlace: Decodable, Hashable {
    var label: String
    var address: String
    var lat: Double
    var lon: Double
}

struct QuietHours: Decodable, Hashable {
    var enabled: Bool
    var start: String
    var end: String
}

struct AppSettings: Decodable {
    var home: HomePlace?
    var reminderLeadMinutes: Int
    var reminderLeadOptions: [Int]
    var quietHours: QuietHours?
    var quietHoursNow: Bool

    enum CodingKeys: String, CodingKey { case home, reminderLeadMinutes, reminderLeadOptions, quietHours, quietHoursNow }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        home = c.opt(HomePlace.self, .home)
        reminderLeadMinutes = c.or(Int.self, .reminderLeadMinutes, 60)
        reminderLeadOptions = c.or([Int].self, .reminderLeadOptions, [0, 15, 60, 180, 1440])
        quietHours = c.opt(QuietHours.self, .quietHours)
        quietHoursNow = c.or(Bool.self, .quietHoursNow, false)
    }
}

struct PairedDevice: Decodable, Identifiable, Hashable {
    let id: String
    var name: String
    var lastSeenAt: Date?
    var thisDevice: Bool
    enum CodingKeys: String, CodingKey { case id, name, lastSeenAt, thisDevice }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.or(String.self, .name, "Device")
        lastSeenAt = c.opt(Date.self, .lastSeenAt)
        thisDevice = c.or(Bool.self, .thisDevice, false)
    }
}

// MARK: - Formatting

enum Fmt {
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// "2d 4h", "5h 20m", "12m"
    static func span(_ seconds: TimeInterval) -> String { Countdown.span(seconds) }

    static func countdown(_ due: Date, now: Date = .now) -> String { Countdown.due(due, now: now) }

    static func dueText(_ due: Date, now: Date = .now) -> String {
        let cal = Calendar.current
        if cal.isDate(due, inSameDayAs: now) { return "Today \(time(due))" }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(due, inSameDayAs: t) { return "Tomorrow \(time(due))" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day ?? 99
        if days > 0 && days < 7 { return "\(due.formatted(.dateTime.weekday(.abbreviated))) \(time(due))" }
        return due.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func ago(_ d: Date, now: Date = .now) -> String {
        let s = now.timeIntervalSince(d)
        if abs(s) < 45 { return "just now" }
        return d.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    static func localDate(_ d: Date = .now) -> String {
        d.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    static func dueColor(_ t: TodoItem, now: Date = .now) -> Color {
        guard let due = t.dueAt, !t.done else { return .secondary }
        if due < now { return .red }
        // Red is the app's colour now, so anything not yet due stays calm.
        return Calendar.current.isDate(due, inSameDayAs: now) ? .orange : .secondary
    }
}

// MARK: - Waiting on you + Tell me when

/// Something your agent needs from you: a question, a yes/no approval, or a draft to send.
struct AskItem: Decodable, Identifiable, Hashable {
    struct Draft: Decodable, Hashable {
        var channel: String
        var to: String?
        var subject: String?
        var body: String
        enum CodingKeys: String, CodingKey { case channel, to, subject, body }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            channel = c.or(String.self, .channel, "email")
            to = c.opt(String.self, .to)
            subject = c.opt(String.self, .subject)
            body = c.or(String.self, .body, "")
        }
    }
    struct Answer: Decodable, Hashable { var choice: String?; var text: String? }

    let id: String
    var kind: String
    var title: String
    var body: String?
    var options: [String]
    var draft: Draft?
    var url: URL?
    var priority: String
    var state: String
    var snoozedUntil: Date?
    var answer: Answer?
    var agentNote: String?
    var createdAt: Date

    enum CodingKeys: String, CodingKey { case id, kind, title, body, options, draft, url, priority, state, snoozedUntil, answer, agentNote, createdAt }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.or(String.self, .kind, "question")
        title = c.or(String.self, .title, "Question")
        body = c.opt(String.self, .body)
        options = c.or([String].self, .options, [])
        draft = c.opt(Draft.self, .draft)
        url = c.opt(URL.self, .url).flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        priority = c.or(String.self, .priority, "normal")
        state = c.or(String.self, .state, "pending")
        snoozedUntil = c.opt(Date.self, .snoozedUntil)
        answer = c.opt(Answer.self, .answer)
        agentNote = c.opt(String.self, .agentNote)
        createdAt = c.or(Date.self, .createdAt, .now)
    }

    var isDraft: Bool { kind == "draft" && draft != nil }
    var isPending: Bool { state == "pending" }
    func isSnoozed(_ now: Date = .now) -> Bool { snoozedUntil.map { $0 > now } ?? false }
    var symbol: String { isDraft ? (draft?.channel == "message" ? "text.bubble" : "envelope") : kind == "approval" ? "checkmark.seal" : "questionmark.bubble" }
    var kindLabel: String { isDraft ? "Draft \(draft?.channel == "message" ? "message" : "email")" : kind == "approval" ? "Needs your OK" : "Question" }
}

/// "Tell me when": something you asked your agent to watch for.
struct WatchAlert: Decodable, Identifiable, Hashable {
    let id: String
    var text: String
    var state: String
    var agentNote: String?
    var firedAt: Date?
    var createdAt: Date

    private struct Fired: Decodable { var at: Date? }
    enum CodingKeys: String, CodingKey { case id, text, state, agentNote, lastFired, createdAt }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = c.or(String.self, .text, "")
        state = c.or(String.self, .state, "active")
        agentNote = c.opt(String.self, .agentNote)
        firedAt = c.opt(Fired.self, .lastFired)?.at
        createdAt = c.or(Date.self, .createdAt, .now)
    }
    var isActive: Bool { state == "active" }
}

// MARK: - Live Activity presets

/// The look a preset gives a Live Activity. Every field is optional: a preset only sets what it cares about.
struct LivePresetFields: Decodable, Hashable {
    var layout: String?
    var style: String?
    var symbol: String?
    var color: String?
    var subtitle: String?
    var status: String?
    var note: String?
    var fromLabel: String?
    var toLabel: String?
    var step: Int?
    var steps: Int?
    var progress: Double?
    var durationMinutes: Int?
    var dismissInMinutes: Int?
    var metrics: [LiveMetric]?
    var look: LAStyle?

    enum CodingKeys: String, CodingKey {
        case look, layout, style, symbol, color, subtitle, status, note, fromLabel, toLabel, step, steps, progress, durationMinutes, dismissInMinutes, metrics
    }
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        layout = c.opt(String.self, .layout); style = c.opt(String.self, .style); symbol = c.opt(String.self, .symbol)
        color = c.opt(String.self, .color); subtitle = c.opt(String.self, .subtitle); status = c.opt(String.self, .status)
        note = c.opt(String.self, .note); fromLabel = c.opt(String.self, .fromLabel); toLabel = c.opt(String.self, .toLabel)
        step = c.opt(Int.self, .step); steps = c.opt(Int.self, .steps); progress = c.opt(Double.self, .progress)
        durationMinutes = c.opt(Int.self, .durationMinutes); dismissInMinutes = c.opt(Int.self, .dismissInMinutes)
        metrics = c.opt(Lossy<LiveMetric>.self, .metrics)?.items
        look = c.opt(LAStyle.self, .look)
    }
}

struct LivePresetItem: Decodable, Identifiable, Hashable {
    var name: String
    var label: String
    var description: String
    /// builtin | agent | user
    var source: String
    var fields: LivePresetFields
    var id: String { name }

    enum CodingKeys: String, CodingKey { case name, label, description, source, fields }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        label = c.or(String.self, .label, name.capitalized)
        description = c.or(String.self, .description, "")
        source = c.or(String.self, .source, "builtin")
        fields = c.opt(LivePresetFields.self, .fields) ?? LivePresetFields()
    }
    var isSaved: Bool { source != "builtin" }
}

// MARK: - Places on the map

/// A place you saved, where you parked, or a pin Instinct dropped.
struct MapPlaceItem: Decodable, Identifiable, Hashable {
    let id: String
    /// user | agent
    var source: String
    /// place | parking | pin
    var kind: String
    var label: String
    var symbol: String?
    var color: String?
    var note: String?
    var address: String?
    var lat: Double
    var lon: Double
    var url: URL?
    /// Other names it goes by ("lsc" for every room in that building).
    var aliases: [String]
    var expiresAt: Date?
    var createdAt: Date

    enum CodingKeys: String, CodingKey { case id, source, kind, label, symbol, color, note, address, lat, lon, url, aliases, expiresAt, createdAt }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        lat = try c.decode(Double.self, forKey: .lat)
        lon = try c.decode(Double.self, forKey: .lon)
        source = c.or(String.self, .source, "user")
        kind = c.or(String.self, .kind, "place")
        label = c.or(String.self, .label, "Place")
        symbol = c.opt(String.self, .symbol)
        color = c.opt(String.self, .color)
        note = c.opt(String.self, .note)
        address = c.opt(String.self, .address)
        url = c.opt(URL.self, .url).flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        aliases = c.or([String].self, .aliases, [])
        expiresAt = c.opt(Date.self, .expiresAt)
        createdAt = c.or(Date.self, .createdAt, .now)
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    var isParking: Bool { kind == "parking" }
    var fromAgent: Bool { source == "agent" }
    var glyph: String { symbol ?? (isParking ? "parkingsign" : fromAgent ? "light.beacon.max" : "star.fill") }
}

// MARK: - Conditions (weather and CTA alerts)

struct Conditions: Decodable {
    struct Weather: Decodable {
        struct Rain: Decodable { var from: Date; var to: Date }
        var tempF: Int
        var feelsF: Int
        var windMph: Int
        var summary: String
        var rain: Rain?
    }
    struct Alert: Decodable, Identifiable {
        var id: String
        var headline: String
        var impact: String
        var major: Bool
        var routes: [String]
        var url: URL?
    }
    var weather: Weather?
    var transitAlerts: [Alert]

    enum CodingKeys: String, CodingKey { case weather, transitAlerts }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        weather = c.opt(Weather.self, .weather)
        transitAlerts = c.opt(Lossy<Alert>.self, .transitAlerts)?.items ?? []
    }

    /// Rain while you'd be out on this trip.
    func rains(between a: Date, and b: Date) -> Bool {
        guard let r = weather?.rain else { return false }
        return r.from < b && r.to > a
    }
}

// MARK: - Austin MetroRail (Capital Metro Red Line)

struct RailStation: Decodable, Identifiable, Hashable {
    var id: String
    var slug: String
    var name: String
    var lat: Double
    var lon: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

struct RailLine: Decodable {
    var stations: [RailStation]
    var validUntil: String?
}

struct RailDeparture: Decodable, Identifiable {
    var tripId: String
    var headsign: String
    /// "north" (toward Leander) or "south" (toward Downtown).
    var direction: String
    var scheduled: Date
    var expected: Date
    var delayS: Int?
    var live: Bool
    var id: String { tripId }

    /// Minutes the train is running late (negative = early), when Capital Metro reports it.
    var lateMinutes: Int? { delayS.map { Int((Double($0) / 60).rounded()) } }
}

struct RailBoard: Decodable {
    var station: RailStation
    var departures: Lossy<RailDeparture>
    var liveFeed: Bool
    var covered: Bool
}

struct RailTrain: Decodable, Identifiable {
    var headsign: String
    var direction: String
    var time: Date
    var id: String { "\(direction)-\(time.timeIntervalSince1970)" }
}

struct RailDay: Decodable {
    var date: String
    var inTimetable: Bool
    var trains: Lossy<RailTrain>
}
