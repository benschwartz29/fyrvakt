import Foundation

enum Config {
    /// The bridge built into this copy of the app, if any. Public builds (`-D PUBLIC_RELEASE`) have none:
    /// people enter their own bridge on the pairing screen. Launch with `-serverURL http://localhost:8787`
    /// to test against a local bridge.
    #if PUBLIC_RELEASE
    static let builtInServer: URL? = nil
    #else
    static let builtInServer: URL? = nil
    #endif
    static var defaultServer: URL { builtInServer ?? URL(string: "https://bridge.invalid")! }

    /// True until someone enters a bridge address, in a build with none built in.
    static var needsBridge: Bool { builtInServer == nil && customServer == nil && !usingTestServer }
    #if os(macOS)
    /// The Mac app has no widgets to share with, so it keeps its data to itself (no group container).
    /// Debug runs against a test bridge get separate storage, so they can't touch the real app's.
    #if PUBLIC_RELEASE
    /// The public download keeps its data apart from a copy built with a bridge built in.
    static let appGroup = "fyrvakt.mac.public"
    #else
    static var appGroup: String { usingTestServer ? "com.benschwartz.instinct.mac.dev" : "com.benschwartz.instinct.mac.shared" }
    #endif
    #else
    static let appGroup = "group.com.benschwartz.instinct"
    #endif

    /// True only in debug builds launched with `-serverURL`.
    static var usingTestServer: Bool {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "serverURL") != nil
        #else
        return false
        #endif
    }

    /// A bridge someone set up for themselves, typed in on the pairing screen (https only).
    static var customServer: URL? {
        guard let s = UserDefaults.standard.string(forKey: "bridgeURL"), let url = try? WatchAPI.validate(s) else { return nil }
        return url
    }

    static var server: URL {
        #if DEBUG
        // Development only: `-serverURL http://localhost:8787`.
        if let s = UserDefaults.standard.string(forKey: "serverURL"), let url = try? WatchAPI.validate(s) { return url }
        #endif
        return customServer ?? defaultServer
    }
}

struct Todo: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var notes: String?
    var dueAt: Date?
    var priority: String
    var source: String
    var done: Bool
    var snoozedUntil: Date?
    /// Only a date was given, or it's handed in and not confirmed: never shown as overdue.
    var noLateLabel = false

    init(id: String, title: String, notes: String?, dueAt: Date?, priority: String, source: String, done: Bool, snoozedUntil: Date?) {
        (self.id, self.title, self.notes, self.dueAt, self.priority, self.source, self.done, self.snoozedUntil) =
            (id, title, notes, dueAt, priority, source, done, snoozedUntil)
    }

    /// Tolerant: a missing or unexpected optional field never breaks the whole screen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        notes = try? c.decodeIfPresent(String.self, forKey: .notes)
        dueAt = try? c.decodeIfPresent(Date.self, forKey: .dueAt)
        priority = (try? c.decodeIfPresent(String.self, forKey: .priority)) ?? "normal"
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? "agent"
        done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        snoozedUntil = try? c.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        noLateLabel = (try? c.decodeIfPresent(Bool.self, forKey: .noLateLabel)) ?? false
    }

    func isOverdue(_ now: Date = .now) -> Bool { !done && !noLateLabel && (dueAt.map { $0 < now } ?? false) }
}

struct ScheduleItem: Codable, Hashable {
    var title: String
    var start: Date?
    var end: Date?
    var allDay: Bool
    var location: String?
    var leaveBy: Date?
    var category: String?

    init(title: String, start: Date?, end: Date?, allDay: Bool, location: String?, leaveBy: Date?, category: String?) {
        (self.title, self.start, self.end, self.allDay, self.location, self.leaveBy, self.category) = (title, start, end, allDay, location, leaveBy, category)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        start = try? c.decodeIfPresent(Date.self, forKey: .start)
        end = try? c.decodeIfPresent(Date.self, forKey: .end)
        allDay = (try? c.decodeIfPresent(Bool.self, forKey: .allDay)) ?? false
        location = try? c.decodeIfPresent(String.self, forKey: .location)
        leaveBy = try? c.decodeIfPresent(Date.self, forKey: .leaveBy)
        category = try? c.decodeIfPresent(String.self, forKey: .category)
    }
}

/// Decodes a list, skipping any item that can't be read instead of failing the whole response.
struct Lossy<T: Decodable>: Decodable {
    var items: [T]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { out.append(v) } else { _ = try? c.decode(Skip.self) }
        }
        items = out
    }
    private struct Skip: Decodable {}
}

struct RideAction: Codable, Hashable {
    let id: String
    var type: String
    var status: String
    var open: Bool
    var note: String?
    var createdAt: Date
    var updatedAt: Date

    var label: String {
        switch status {
        case "pending": "Request sent"
        case "acknowledged": "Your agent got it"
        case "in_progress": "On it"
        case "done": "Done"
        case "cancelled": "Cancelled"
        case "failed": "Couldn't complete"
        default: status.capitalized
        }
    }
}

struct AgentStatus: Codable, Hashable {
    var state: String
    var label: String
    var detail: String?
    var updatedAt: Date

    /// Grey out after 10 minutes without an update (matches the phone app).
    func isStale(_ now: Date = .now) -> Bool { now.timeIntervalSince(updatedAt) > 600 }
}

struct UrgentUpdate: Codable, Hashable {
    let id: String
    var title: String
    var body: String?
    var priority: String
}

/// A Live Activity your agent asked for: a countdown, a timer, a progress bar or a status line on
/// the Lock Screen and in the Dynamic Island.
/// A small label/value tile on a "stats" Live Activity.
struct LiveMetric: Codable, Hashable {
    var label: String
    var value: String
}

struct AgentLiveActivity: Codable, Hashable, Identifiable {
    let id: String
    var title: String
    var subtitle: String?
    /// countdown | timer | progress | status
    var style: String
    /// When a countdown ends.
    var targetAt: Date?
    /// When a timer started counting up.
    var startedAt: Date?
    /// 0...1 for the progress style.
    var progress: Double?
    var status: String?
    var note: String?
    /// SF Symbol name (the app falls back to "light.beacon.max" if this OS doesn't know it).
    var symbol: String?
    /// A colour name ("blue", "mint"…) or "#RRGGBB".
    var color: String?
    /// https link opened when you tap it.
    var url: String?
    /// active | ended | dismissed
    var state: String
    /// When the bridge ends it on its own.
    var endAt: Date?
    /// How long the final state stays on the Lock Screen after it ends.
    var dismissInMinutes: Int?
    /// When it ended or was dismissed (the linger counts from here).
    var endedAt: Date?
    var updatedAt: Date
    /// standard | hero | journey | steps | ring | stats (how the card is laid out)
    var layout: String?
    var preset: String?
    /// Replaces the big value, e.g. "6 of 8".
    var valueText: String?
    var fromLabel: String?
    var toLabel: String?
    var step: Int?
    var steps: Int?
    /// Names of the stages, when the bridge was given a list.
    var stepNames: [String]?
    var metrics: [LiveMetric]?
    /// How the card looks; nil uses your default look.
    var look: LAStyle? = nil
    /// agent | user (built in the app)
    var source: String?
    var createdAt: Date?

    var isActive: Bool { state == "active" }

    static let styles: Set<String> = ["countdown", "timer", "progress", "status"]
    static let layouts: Set<String> = ["standard", "hero", "journey", "steps", "ring", "stats"]

    init(id: String, title: String, subtitle: String? = nil, style: String = "status", targetAt: Date? = nil, startedAt: Date? = nil,
         progress: Double? = nil, status: String? = nil, note: String? = nil, symbol: String? = nil, color: String? = nil,
         url: String? = nil, state: String = "active", endAt: Date? = nil, dismissInMinutes: Int? = nil, endedAt: Date? = nil,
         updatedAt: Date = .now, layout: String? = nil, preset: String? = nil, valueText: String? = nil, fromLabel: String? = nil,
         toLabel: String? = nil, step: Int? = nil, steps: Int? = nil, metrics: [LiveMetric]? = nil, source: String? = nil) {
        (self.layout, self.preset, self.valueText, self.fromLabel, self.toLabel) = (layout, preset, valueText, fromLabel, toLabel)
        (self.step, self.steps, self.metrics, self.source) = (step, steps, metrics, source)
        createdAt = nil
        (self.id, self.title, self.subtitle, self.style, self.targetAt, self.startedAt, self.progress) = (id, title, subtitle, style, targetAt, startedAt, progress)
        (self.status, self.note, self.symbol, self.color, self.url, self.state) = (status, note, symbol, color, url, state)
        (self.endAt, self.dismissInMinutes, self.endedAt, self.updatedAt) = (endAt, dismissInMinutes, endedAt, updatedAt)
    }

    /// Tolerant: an unknown style shows as a plain status, and one missing what it needs (a
    /// countdown without an end, a progress bar without a value) does too.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? "Fyrvakt"
        subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        targetAt = try? c.decodeIfPresent(Date.self, forKey: .targetAt)
        startedAt = try? c.decodeIfPresent(Date.self, forKey: .startedAt)
        progress = (try? c.decodeIfPresent(Double.self, forKey: .progress)).map { min(max($0, 0), 1) }
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        symbol = try? c.decodeIfPresent(String.self, forKey: .symbol)
        color = try? c.decodeIfPresent(String.self, forKey: .color)
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "active"
        endAt = try? c.decodeIfPresent(Date.self, forKey: .endAt)
        dismissInMinutes = try? c.decodeIfPresent(Int.self, forKey: .dismissInMinutes)
        endedAt = try? c.decodeIfPresent(Date.self, forKey: .endedAt)
        updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? .now
        // Unknown layouts (a newer bridge) simply show as the standard card.
        layout = (try? c.decodeIfPresent(String.self, forKey: .layout)).flatMap { Self.layouts.contains($0) ? $0 : nil }
        preset = try? c.decodeIfPresent(String.self, forKey: .preset)
        valueText = try? c.decodeIfPresent(String.self, forKey: .valueText)
        fromLabel = try? c.decodeIfPresent(String.self, forKey: .fromLabel)
        toLabel = try? c.decodeIfPresent(String.self, forKey: .toLabel)
        step = try? c.decodeIfPresent(Int.self, forKey: .step)
        steps = try? c.decodeIfPresent(Int.self, forKey: .steps)
        stepNames = try? c.decodeIfPresent([String].self, forKey: .stepNames)
        metrics = (try? c.decodeIfPresent(Lossy<LiveMetric>.self, forKey: .metrics))?.items
        look = try? c.decodeIfPresent(LAStyle.self, forKey: .look)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        var s = (try? c.decodeIfPresent(String.self, forKey: .style)).flatMap { Self.styles.contains($0) ? $0 : nil } ?? "status"
        if (s == "countdown" && targetAt == nil) || (s == "progress" && progress == nil) { s = "status" }
        style = s
    }

    /// The link to open, only if it's https.
    var link: URL? { url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil } }

    /// Short text for small spaces (menu bar, complications): "12m", "1h 5m", "40%", or the status.
    func shortValue(now: Date = .now) -> String? {
        switch style {
        case "countdown": return targetAt.map { $0 > now ? Countdown.short($0, now: now) : status ?? "Now" }
        case "timer": return Countdown.span(now.timeIntervalSince(startedAt ?? updatedAt))
        case "progress": return progress.map { "\(Int(($0 * 100).rounded()))%" }
        default: return status
        }
    }
}

/// What a Live Activity sync did, so the app can tell the bridge (and nudge you about ones that
/// can only start once the app is open).
struct AgentActivitySyncResult {
    /// Put on the Lock Screen just now.
    var started: [String] = []
    /// You swiped these away on the Lock Screen.
    var userDismissed: [String] = []
    /// New ones that need the app in the foreground before iOS lets them start.
    var waitingToStart: [AgentLiveActivity] = []
}

/// The accent colour picked in the iPhone app, so the watch and widgets can match it.
struct ThemeChoice: Codable, Hashable {
    var accent: String
    var custom: String?
}

struct Glance: Codable, Hashable {
    var now: Date
    var nextDue: Todo?
    var overdueCount: Int
    var dueTodayCount: Int
    var openCount: Int
    var todos: [Todo]
    var nextEvent: ScheduleItem?
    /// Upcoming events for agenda widgets (newer bridges only).
    var events: [ScheduleItem]? = nil
    var ride: RideAction?
    var agentStatus: AgentStatus?
    var unreadCount: Int
    var latestUrgent: UrgentUpdate?
    /// Live Activities from your agent: active ones plus any that ended in the last 30 minutes or are still lingering (newer bridges only).
    var liveActivities: [AgentLiveActivity]? = nil
    /// The accent colour set on the phone (newer bridges only).
    var theme: ThemeChoice? = nil
    /// Questions and approvals waiting on you, and projects that need your answer (newer bridges only).
    var waitingCount = 0
    var projectsNeedingYou = 0

    init(now: Date, nextDue: Todo?, overdueCount: Int, dueTodayCount: Int, openCount: Int, todos: [Todo], nextEvent: ScheduleItem?,
         events: [ScheduleItem]? = nil, ride: RideAction?, agentStatus: AgentStatus?, unreadCount: Int, latestUrgent: UrgentUpdate?,
         liveActivities: [AgentLiveActivity]? = nil, theme: ThemeChoice? = nil) {
        self.now = now; self.nextDue = nextDue; self.overdueCount = overdueCount; self.dueTodayCount = dueTodayCount
        self.openCount = openCount; self.todos = todos; self.nextEvent = nextEvent; self.events = events; self.ride = ride
        self.agentStatus = agentStatus; self.unreadCount = unreadCount; self.latestUrgent = latestUrgent
        self.liveActivities = liveActivities
        self.theme = theme
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        now = (try? c.decode(Date.self, forKey: .now)) ?? .now
        nextDue = try? c.decodeIfPresent(Todo.self, forKey: .nextDue)
        overdueCount = (try? c.decode(Int.self, forKey: .overdueCount)) ?? 0
        dueTodayCount = (try? c.decode(Int.self, forKey: .dueTodayCount)) ?? 0
        openCount = (try? c.decode(Int.self, forKey: .openCount)) ?? 0
        todos = (try? c.decode(Lossy<Todo>.self, forKey: .todos).items) ?? []
        nextEvent = try? c.decodeIfPresent(ScheduleItem.self, forKey: .nextEvent)
        events = try? c.decodeIfPresent(Lossy<ScheduleItem>.self, forKey: .events)?.items
        ride = try? c.decodeIfPresent(RideAction.self, forKey: .ride)
        agentStatus = try? c.decodeIfPresent(AgentStatus.self, forKey: .agentStatus)
        unreadCount = (try? c.decode(Int.self, forKey: .unreadCount)) ?? 0
        latestUrgent = try? c.decodeIfPresent(UrgentUpdate.self, forKey: .latestUrgent)
        liveActivities = try? c.decodeIfPresent(Lossy<AgentLiveActivity>.self, forKey: .liveActivities)?.items
        theme = try? c.decodeIfPresent(ThemeChoice.self, forKey: .theme)
        waitingCount = (try? c.decode(Int.self, forKey: .waitingCount)) ?? 0
        projectsNeedingYou = (try? c.decode(Int.self, forKey: .projectsNeedingYou)) ?? 0
    }

    static let sample = Glance(
        now: .now,
        nextDue: Todo(id: "s1", title: "Review Econ ch. 4–6", notes: nil, dueAt: .now.addingTimeInterval(2.5 * 3600),
                      priority: "high", source: "agent", done: false, snoozedUntil: nil),
        overdueCount: 0, dueTodayCount: 2, openCount: 4, todos: [],
        nextEvent: ScheduleItem(title: "Coffee shop shift", start: .now.addingTimeInterval(3600), end: nil, allDay: false,
                                location: "Bean There", leaveBy: .now.addingTimeInterval(25 * 60), category: "shift"),
        ride: nil,
        agentStatus: AgentStatus(state: "working", label: "Checking Populi", detail: nil, updatedAt: .now),
        unreadCount: 1, latestUrgent: nil)
}

struct Credentials: Codable, Equatable {
    var serverURL: URL
    var token: String
    var deviceId: String
}

// MARK: - Countdown text ("2d 4h", "5h 20m", "12m")

enum Countdown {
    static func span(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((abs(seconds) / 60).rounded()))
        let d = m / 1440, h = (m % 1440) / 60, mm = m % 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return mm > 0 ? "\(h)h \(mm)m" : "\(h)h" }
        return "\(mm)m"
    }

    static func due(_ date: Date, now: Date = .now) -> String {
        let s = date.timeIntervalSince(now)
        return s >= 0 ? "due in \(span(s))" : "\(span(s)) overdue"
    }

    /// Very short form for small complications: "45m", "5h", "47h", "3d", "-1d".
    /// Hours are shown up to 2 days (so 47h isn't rounded down to "1d"), and values round to nearest.
    static func short(_ date: Date, now: Date = .now) -> String {
        let s = date.timeIntervalSince(now)
        let m = max(1, Int((abs(s) / 60).rounded()))
        let text = m < 60 ? "\(m)m" : m < 48 * 60 ? "\(Int((Double(m) / 60).rounded()))h" : "\(Int((Double(m) / 1440).rounded()))d"
        return s < 0 ? "-\(text)" : text
    }
}


/// How a Live Activity looks. Every field is optional: what's left out comes from your default look,
/// then from the paper style. Kept as plain strings so it stays small inside ActivityKit's 4 KB.
struct LAStyle: Codable, Hashable {
    /// paper (follows the Lock Screen) | cream | charcoal | white | black | deep | bright | glass | custom
    var surface: String? = nil
    var surfaceHex: String? = nil
    var inkHex: String? = nil
    /// ruled | grid | dots | plain
    var pattern: String? = nil
    var margin: Bool? = nil
    var wash: Bool? = nil
    var border: Bool? = nil
    /// serif | system | rounded | mono
    var font: String? = nil
    /// compact | regular | roomy
    var density: String? = nil
    /// badge | plain | none
    var icon: String? = nil
    /// small | regular | large
    var valueSize: String? = nil
    /// thin | regular | thick
    var bar: String? = nil
    /// icon | value | progress | none
    var islandLeft: String? = nil
    var islandRight: String? = nil
    /// tint | white
    var islandColor: String? = nil

    var isEmpty: Bool { self == LAStyle() }

    /// Fills anything this leaves out from `base`.
    func over(_ base: LAStyle) -> LAStyle {
        LAStyle(surface: surface ?? base.surface, surfaceHex: surfaceHex ?? base.surfaceHex, inkHex: inkHex ?? base.inkHex,
                pattern: pattern ?? base.pattern, margin: margin ?? base.margin, wash: wash ?? base.wash, border: border ?? base.border,
                font: font ?? base.font, density: density ?? base.density, icon: icon ?? base.icon, valueSize: valueSize ?? base.valueSize,
                bar: bar ?? base.bar, islandLeft: islandLeft ?? base.islandLeft, islandRight: islandRight ?? base.islandRight,
                islandColor: islandColor ?? base.islandColor)
    }

    /// As the bridge expects it.
    var bridgeFields: [String: Any] {
        var b: [String: Any] = [:]
        let strings: [(String, String?)] = [
            ("surface", surface), ("surface_hex", surfaceHex), ("ink_hex", inkHex), ("pattern", pattern), ("font", font), ("density", density),
            ("icon", icon), ("value_size", valueSize), ("bar", bar), ("island_left", islandLeft), ("island_right", islandRight), ("island_color", islandColor),
        ]
        for (k, v) in strings { if let v { b[k] = v } }
        if let margin { b["margin"] = margin }
        if let wash { b["wash"] = wash }
        if let border { b["border"] = border }
        return b
    }

    /// Your default look, shared with the widgets through the app group.
    static var saved: LAStyle {
        get { (Theme.defaults.data(forKey: "liveLook")).flatMap { try? JSONDecoder().decode(LAStyle.self, from: $0) } ?? LAStyle() }
        set { Theme.defaults.set(try? JSONEncoder().encode(newValue), forKey: "liveLook") }
    }
}
