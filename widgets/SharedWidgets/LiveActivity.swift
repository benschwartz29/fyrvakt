import ActivityKit
import AppIntents
import Foundation
import WidgetKit

/// One Live Activity on the Lock Screen / Dynamic Island. Countdowns are drawn by iOS from
/// `target`, so they keep ticking with no network and no updates (works on a free Apple ID).
struct InstinctActivityAttributes: ActivityAttributes {
    /// `custom` ones are made by your agent (see `LiveActivities.syncAgent`). `compass` points the way to a place
    /// (the app keeps it turning while it tracks your location; see CompassGuide).
    enum Kind: String, Codable, Hashable { case leave, deadline, ride, custom, compass }

    struct ContentState: Codable, Hashable {
        var title: String
        var subtitle: String?
        /// When the countdown hits zero (leave-by time or deadline). nil for rides.
        var target: Date?
        /// Ride status text, e.g. "On it", and the note from your assistant.
        var status: String?
        var note: String?
        var updatedAt: Date
        // Agent-made activities only. Optional, so activities that are already running still decode.
        /// countdown | timer | progress | status
        var style: String? = nil
        var progress: Double? = nil
        var symbol: String? = nil
        var color: String? = nil
        /// When a timer started counting up.
        var startedAt: Date? = nil
        /// No longer filled in (it only ate into ActivityKit's 4 KB; the tap link comes from the glance).
        /// Kept so activities that are already running still decode.
        var url: String? = nil
        // How the card is laid out, and what each layout shows (all optional: older activities still decode).
        /// standard | hero | journey | steps | ring | stats
        var layout: String? = nil
        var valueText: String? = nil
        var fromLabel: String? = nil
        var toLabel: String? = nil
        var step: Int? = nil
        var steps: Int? = nil
        var stepNames: [String]? = nil
        var metrics: [LiveMetric]? = nil
        /// How the card looks (nil: your default look).
        var look: LAStyle? = nil
        // Compass only.
        /// Which way to turn the arrow, in degrees clockwise from straight up.
        var arrow: Double? = nil
        /// Metres to go.
        var distance: Double? = nil
        /// What the arrow is relative to: heading (where the phone points), course (where you're walking) or north.
        var reference: String? = nil
        var arrived: Bool? = nil
    }

    var kind: Kind
    /// The to-do, ride or agent activity this is about (for the Done button and for ending it automatically).
    var itemId: String
    var startedAt: Date
}

enum LiveActivities {
    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    static var current: [Activity<InstinctActivityAttributes>] { Activity<InstinctActivityAttributes>.activities }

    static func isRunning(_ kind: InstinctActivityAttributes.Kind, _ itemId: String) -> Bool {
        current.contains { $0.attributes.kind == kind && $0.attributes.itemId == itemId && $0.activityState == .active }
    }

    /// iOS keeps a Live Activity at most ~8 hours; we also mark it stale at the target time so it can say "now".
    @discardableResult
    static func start(_ kind: InstinctActivityAttributes.Kind, itemId: String, state: InstinctActivityAttributes.ContentState) throws -> Bool {
        guard enabled, !isRunning(kind, itemId) else { return false }
        // Only one of each kind at a time keeps the Lock Screen tidy (your agent's can run side by side).
        for a in current where a.attributes.kind == kind && kind != .custom { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        let attrs = InstinctActivityAttributes(kind: kind, itemId: itemId, startedAt: .now)
        let stale = state.target.map { $0.addingTimeInterval(1) } ?? Date.now.addingTimeInterval(4 * 3600)
        _ = try Activity.request(attributes: attrs, content: .init(state: state, staleDate: stale), pushType: nil)
        return true
    }

    /// With no kind, ends Instinct's own countdowns; your agent's stay (see `endAllAgent`).
    static func end(_ kind: InstinctActivityAttributes.Kind? = nil, itemId: String? = nil) async {
        // With no kind: Instinct's own countdowns only. Your agent's and the compass have their own End.
        for a in current where (kind == nil ? ![.custom, .compass].contains(a.attributes.kind) : a.attributes.kind == kind) && (itemId == nil || a.attributes.itemId == itemId) {
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Running cards only redraw when they get an update: nudge them after your default look changes.
    static func redrawAll() async {
        for a in current where a.activityState == .active {
            var s = a.content.state
            s.updatedAt = .now
            await a.update(.init(state: s, staleDate: a.content.staleDate))
        }
    }

    /// Bring running activities in line with fresh data: update ride status, end finished items.
    static func sync(with g: Glance?, now: Date = .now) async {
        guard let g else { return }
        // Stale ones (past their stale date, e.g. a deadline that has passed) still need ending when the data says so.
        for a in current where a.activityState == .active || a.activityState == .stale {
            switch a.attributes.kind {
            case .deadline:
                let open = g.todos.first { $0.id == a.attributes.itemId && !$0.done }
                if let todo = open, let due = todo.dueAt {
                    if due != a.content.state.target || todo.title != a.content.state.title {
                        var s = a.content.state
                        s.title = todo.title; s.target = due; s.updatedAt = now
                        await a.update(.init(state: s, staleDate: due.addingTimeInterval(1)))
                    }
                } else {
                    await a.end(nil, dismissalPolicy: .immediate) // done, deleted or deadline removed
                }
            case .leave:
                // Gone 30 minutes after it was time to leave.
                if let t = a.content.state.target, now.timeIntervalSince(t) > 30 * 60 { await a.end(nil, dismissalPolicy: .immediate) }
            case .ride:
                guard let ride = g.ride, ride.id == a.attributes.itemId else {
                    await a.end(nil, dismissalPolicy: .default)
                    continue
                }
                var s = a.content.state
                if s.status != ride.label || s.note != ride.note {
                    s.status = ride.label; s.note = ride.note; s.updatedAt = now
                    await a.update(.init(state: s, staleDate: now.addingTimeInterval(4 * 3600)))
                }
                if !ride.open { await a.end(.init(state: s, staleDate: nil), dismissalPolicy: .after(now.addingTimeInterval(15 * 60))) }
            case .custom, .compass:
                continue // kept in step by syncAgent, or by CompassGuide while it runs
            }
        }
    }

    /// Auto-start (if you turned it on): a leave-by countdown when it's within 90 minutes.
    static func autoStartLeave(_ g: Glance?, now: Date = .now) {
        guard UserDefaults(suiteName: Config.appGroup)?.bool(forKey: "autoLeaveActivity") ?? false,
              let ev = g?.nextEvent, let leave = ev.leaveBy,
              leave.timeIntervalSince(now) < 90 * 60, leave.timeIntervalSince(now) > -5 * 60 else { return }
        _ = try? startLeave(ev)
    }

    @discardableResult
    static func startLeave(_ ev: ScheduleItem) throws -> Bool {
        guard let leave = ev.leaveBy else { return false }
        let sub = [ev.start.map { "Starts \($0.formatted(date: .omitted, time: .shortened))" }, ev.location].compactMap { $0 }.joined(separator: " · ")
        return try start(.leave, itemId: "\(ev.title)|\(leave.timeIntervalSince1970)",
                         state: .init(title: ev.title, subtitle: sub.isEmpty ? nil : sub, target: leave, status: nil, note: nil, updatedAt: .now))
    }

    @discardableResult
    static func startDeadline(_ t: Todo) throws -> Bool {
        guard let due = t.dueAt else { return false }
        return try start(.deadline, itemId: t.id, state: .init(title: t.title, subtitle: t.notes, target: due, status: nil, note: nil, updatedAt: .now))
    }

    @discardableResult
    static func startRide(_ r: RideAction) throws -> Bool {
        try start(.ride, itemId: r.id, state: .init(title: "Get me home", subtitle: nil, target: nil, status: r.label, note: r.note, updatedAt: .now))
    }

    // MARK: Live Activities from your agent

    // With a free Apple account there's no push, so iOS only lets the app START one while it's
    // open. Updating and ending work from background refresh too. Bookkeeping (app-group defaults):
    private enum AgentKey {
        /// Ids this phone put on the Lock Screen.
        static let started = "agentLA.started"
        /// Ids the app ended itself (so they don't look swiped away).
        static let endedByApp = "agentLA.endedByApp"
        /// Ids you swiped away or removed: never started again.
        static let dismissed = "agentLA.dismissed"
        /// Ids we already sent a "tap to add it" notification for (written by LocalAlerts).
        static let announced = "agentLA.announced"
        static let all = [started, endedByApp, dismissed, announced]
        /// Changes on every install (a reinstall can take activities down without you touching them).
        static let install = "agentLA.install"
        /// Whether Live Activities were on at the end of the last sync.
        static let lastEnabled = "agentLA.lastEnabled"
    }

    private static var group: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }
    private static func ids(_ key: String) -> Set<String> { Set(group.stringArray(forKey: key) ?? []) }
    private static func mark(_ id: String, _ key: String) { group.set(Array(ids(key).union([id])), forKey: key) }
    private static func unmark(_ id: String, _ key: String) { group.set(Array(ids(key).subtracting([id])), forKey: key) }

    /// The "Let your agent add Live Activities" switch in Settings (on unless you turn it off).
    static var agentAllowed: Bool { group.object(forKey: "agentLiveActivities") as? Bool ?? true }

    private static func isLive(_ a: Activity<InstinctActivityAttributes>) -> Bool { a.activityState == .active || a.activityState == .stale }

    private static func running(_ id: String) -> Activity<InstinctActivityAttributes>? {
        current.first { $0.attributes.kind == .custom && $0.attributes.itemId == id && isLive($0) }
    }

    /// iOS still lists it as dismissed: you swiped it away (not ended by iOS, a reinstall or the Settings switch).
    private static func swipedAway(_ id: String) -> Bool {
        current.contains { $0.attributes.kind == .custom && $0.attributes.itemId == id && $0.activityState == .dismissed }
    }

    /// When this copy of the app was installed (the executable is new on every install).
    private static var installMarker: Double? {
        (try? Bundle.main.executableURL?.resourceValues(forKeys: [.creationDateKey]))?.creationDate?.timeIntervalSince1970
    }

    /// Live Activities were turned off in iOS Settings, which ends them all: none of that is a swipe.
    @MainActor
    static func noteActivitiesDisabled() {
        let dismissed = ids(AgentKey.dismissed)
        for id in ids(AgentKey.started) where !dismissed.contains(id) { mark(id, AgentKey.endedByApp) }
    }

    static func agentState(_ i: AgentLiveActivity) -> InstinctActivityAttributes.ContentState {
        .init(title: i.title, subtitle: i.subtitle, target: i.targetAt, status: i.status, note: i.note, updatedAt: i.updatedAt,
              style: i.style, progress: i.progress, symbol: i.symbol, color: i.color,
              startedAt: i.style == "timer" ? i.startedAt ?? i.updatedAt : i.startedAt,
              layout: i.layout, valueText: i.valueText, fromLabel: i.fromLabel, toLabel: i.toLabel,
              step: i.step, steps: i.steps, stepNames: i.stepNames, metrics: i.metrics, look: i.look)
    }

    /// A countdown can say "Now" once it's over; the rest go stale when the bridge would end them.
    private static func staleDate(_ i: AgentLiveActivity, now: Date) -> Date {
        if i.style == "countdown", let t = i.targetAt { return t.addingTimeInterval(1) }
        return i.endAt ?? now.addingTimeInterval(8 * 3600)
    }

    /// Brings your agent's Live Activities on this phone in line with the bridge: starts new ones
    /// (only when `canStart`, i.e. the app is on screen), updates running ones, ends finished ones,
    /// and notices the ones you swiped away. `items == nil` means the fetch failed: nothing changes.
    /// `canStart` is checked right before each start (so a sign-out mid-sync stops it).
    @MainActor
    static func syncAgent(_ items: [AgentLiveActivity]?, canStart: @autoclosure () -> Bool, now: Date = .now) async -> AgentActivitySyncResult {
        var result = AgentActivitySyncResult()
        guard let items else { return result }
        let listed = Set(items.map(\.id))
        // Forget ids the bridge no longer lists (unless one is still on screen).
        let onScreen = Set(current.filter { $0.attributes.kind == .custom }.map(\.attributes.itemId))
        for key in AgentKey.all { group.set(Array(ids(key).intersection(listed.union(onScreen))), forKey: key) }
        // Reinstalled since the last sync: the ones that went down with it weren't swiped away.
        if let install = installMarker {
            if let last = group.object(forKey: AgentKey.install) as? Double, last != install {
                for id in ids(AgentKey.started) where running(id) == nil { mark(id, AgentKey.endedByApp) }
            }
            group.set(install, forKey: AgentKey.install)
        }
        // Off at the last sync (maybe back on now): those weren't swiped away either.
        if group.object(forKey: AgentKey.lastEnabled) as? Bool == false { noteActivitiesDisabled() }

        let allowed = agentAllowed && enabled
        for item in items {
            // Each check-then-start below runs without a suspension, so two syncs can't both start one.
            let live = running(item.id)
            if item.isActive {
                if let a = live {
                    if !agentAllowed {
                        mark(item.id, AgentKey.endedByApp)
                        await a.end(nil, dismissalPolicy: .immediate)
                        continue
                    }
                    let fresh = agentState(item)
                    var old = a.content.state
                    old.updatedAt = fresh.updatedAt
                    if old != fresh { await a.update(.init(state: fresh, staleDate: staleDate(item, now: now))) }
                } else if ids(AgentKey.dismissed).contains(item.id) {
                    // Already gone from this phone. Still active on the bridge means the earlier
                    // "dismissed" didn't get through, so say it again (it's idempotent).
                    result.userDismissed.append(item.id)
                } else if ids(AgentKey.started).contains(item.id) && !ids(AgentKey.endedByApp).contains(item.id) {
                    if enabled && swipedAway(item.id) {
                        // We started it, didn't end it, and iOS says it was dismissed: don't bring it back.
                        mark(item.id, AgentKey.dismissed)
                        result.userDismissed.append(item.id)
                    } else {
                        // Live Activities were turned off in iOS Settings (which ends them all), iOS ended it,
                        // or it's gone without a trace: not a swipe, so it comes back rather than being lost.
                        mark(item.id, AgentKey.endedByApp)
                    }
                } else if allowed {
                    guard canStart() else {
                        result.waitingToStart.append(item)
                        continue
                    }
                    let attrs = InstinctActivityAttributes(kind: .custom, itemId: item.id, startedAt: item.createdAt ?? now)
                    // Too many Live Activities (or any other refusal): skip it, try again next sync.
                    guard (try? Activity.request(attributes: attrs, content: .init(state: agentState(item), staleDate: staleDate(item, now: now)), pushType: nil)) != nil else { continue }
                    mark(item.id, AgentKey.started)
                    unmark(item.id, AgentKey.endedByApp)
                    result.started.append(item.id)
                }
            } else if let a = live {
                // Ended or dismissed on the bridge: show the final state, kept for a while if asked.
                mark(item.id, AgentKey.endedByApp)
                let linger = item.state == "ended" ? item.dismissInMinutes ?? 0 : 0
                var final = agentState(item)
                // A finished countdown or timer would otherwise keep ticking: show the final word instead.
                if final.style == "countdown" || final.style == "timer" {
                    final.style = "status"
                    final.status = item.status ?? "Done"
                }
                // Counted from when it ended (older bridges don't send ended_at, so from now).
                let until = (item.endedAt ?? now).addingTimeInterval(TimeInterval(linger * 60))
                await a.end(.init(state: final, staleDate: nil),
                            dismissalPolicy: linger > 0 && until > now ? .after(until) : .immediate)
            }
        }
        // On screen but no longer listed (pruned, or from another pairing): take it down.
        for a in current where a.attributes.kind == .custom && isLive(a) && !listed.contains(a.attributes.itemId) {
            mark(a.attributes.itemId, AgentKey.endedByApp)
            await a.end(nil, dismissalPolicy: .immediate)
        }
        group.set(enabled, forKey: AgentKey.lastEnabled)
        return result
    }

    /// You removed one in the app: take it off the Lock Screen and never start it again.
    @MainActor
    static func dismissAgent(_ id: String) async {
        mark(id, AgentKey.dismissed)
        mark(id, AgentKey.endedByApp)
        for a in current where a.attributes.kind == .custom && a.attributes.itemId == id {
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Takes all of your agent's activities down (switch turned off, or unpaired). They come back
    /// the next time the app is open if they're still active and the switch is on.
    @MainActor
    static func endAllAgent() async {
        for a in current where a.attributes.kind == .custom {
            mark(a.attributes.itemId, AgentKey.endedByApp)
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }
}

// MARK: - Buttons on widgets and on the Live Activity itself

/// Starts a countdown for what's next (leave-by if it's soon, otherwise the next deadline).
/// A LiveActivityIntent runs in the app's process, which is allowed to start Live Activities.
struct StartCountdownIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Fyrvakt countdown"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        var g = GlanceCache.load()
        if let creds = CredentialStore.load(), let fresh = try? await WatchAPI(creds).glance() {
            g = fresh
            GlanceCache.save(fresh)
        }
        let now = Date.now
        if let ev = g?.nextEvent, let leave = ev.leaveBy, leave.timeIntervalSince(now) < 3 * 3600, leave > now.addingTimeInterval(-5 * 60) {
            try LiveActivities.startLeave(ev)
        } else if let t = g?.nextDue {
            try LiveActivities.startDeadline(t)
        }
        return .result()
    }
}

struct EndActivitiesIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "End Fyrvakt countdown"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await LiveActivities.end()
        return .result()
    }
}
