import CoreLocation
import Foundation
import UserNotifications

/// Free notifications (no Apple push account needed), all scheduled on this device:
/// deadline reminders, leave-by alerts, a morning summary, and alerts for new urgent updates found
/// when the app syncs. Reminders carry buttons (Mark done, Snooze…) that work from the Lock Screen
/// and the Apple Watch.
@MainActor
enum LocalAlerts {
    private static let center = UNUserNotificationCenter.current()
    private static var defaults: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }

    // MARK: Settings

    static var remindersOn: Bool {
        get { defaults.object(forKey: "localReminders") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "localReminders") }
    }

    static var updateAlertsOn: Bool {
        get { defaults.object(forKey: "localUpdateAlerts") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "localUpdateAlerts") }
    }

    static var leaveAlertsOn: Bool {
        get { defaults.object(forKey: "leaveAlerts") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "leaveAlerts") }
    }

    static var digestOn: Bool {
        get { defaults.object(forKey: "morningDigest") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "morningDigest") }
    }

    /// Minutes after midnight (default 8:00 AM).
    static var digestTime: Int {
        get { defaults.object(forKey: "morningDigestTime") as? Int ?? 8 * 60 }
        set { defaults.set(newValue, forKey: "morningDigestTime") }
    }

    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func status() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }

    static func pendingCount() async -> Int { await center.pendingNotificationRequests().count }

    // MARK: Buttons on notifications

    enum Action {
        static let todoCategory = "TODO", updateCategory = "UPDATE", leaveCategory = "LEAVE"
        static let done = "DONE", snoozeHour = "SNOOZE_1H", snoozeTomorrow = "SNOOZE_TOMORROW"
        static let read = "READ", directions = "DIRECTIONS"
        static let askOption = "ASK_OPTION_", askLater = "ASK_LATER", askReply = "ASK_REPLY", askOpen = "ASK_OPEN"
    }

    /// Each pending ask gets its own category, since its buttons are its own options.
    private static var askCategories: [UNNotificationCategory] = []

    /// Call once at launch so iOS/macOS know which buttons each kind of notification has.
    static func registerCategories(asks: [AskItem]? = nil) {
        func action(_ id: String, _ title: String, _ symbol: String, _ options: UNNotificationActionOptions = []) -> UNNotificationAction {
            UNNotificationAction(identifier: id, title: title, options: options, icon: UNNotificationActionIcon(systemImageName: symbol))
        }
        if let asks {
            askCategories = asks.prefix(20).map { a in
                var actions: [UNNotificationAction] = []
                if a.isDraft {
                    actions.append(action(Action.askOpen, "Review & send", "envelope.open", .foreground))
                } else {
                    actions += a.options.prefix(3).enumerated().map { i, o in
                        action("\(Action.askOption)\(i)", o, i == 0 ? "checkmark" : "circle", .authenticationRequired)
                    }
                    actions.append(UNTextInputNotificationAction(identifier: Action.askReply, title: "Reply…", options: [.authenticationRequired],
                                                                 icon: UNNotificationActionIcon(systemImageName: "text.bubble"),
                                                                 textInputButtonTitle: "Send", textInputPlaceholder: "Your answer"))
                }
                actions.append(action(Action.askLater, "Later", "clock"))
                return UNNotificationCategory(identifier: "ASK-\(a.id)", actions: actions, intentIdentifiers: [])
            }
        }
        center.setNotificationCategories(Set([
            UNNotificationCategory(identifier: Action.todoCategory, actions: [
                action(Action.done, "Mark done", "checkmark.circle"),
                action(Action.snoozeHour, "Snooze 1 hour", "moon.zzz"),
                action(Action.snoozeTomorrow, "Tomorrow morning", "sunrise"),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Action.updateCategory, actions: [
                action(Action.read, "Mark read", "envelope.open"),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Action.leaveCategory, actions: [
                action(Action.directions, "Directions", "location.north.line", .foreground),
            ], intentIdentifiers: []),
        ] + askCategories))
    }

    // MARK: Everything at once

    /// Re-plans every scheduled notification from fresh data. Cheap to call: each kind only
    /// rewrites its notifications when something actually changed.
    static func plan(todos: [TodoItem], today: TodayData?, glance: Glance?, settings: AppSettings?, force: Bool = false) async {
        let lead = settings?.reminderLeadMinutes ?? 60
        await scheduleReminders(todos, leadMinutes: lead, force: force)
        let agenda = agenda(today: today, glance: glance)
        await scheduleLeave(agenda, force: force)
        await scheduleDigest(todos: todos, agenda: agenda, force: force)
        if let today { announce(today.updates, quietNow: settings?.quietHoursNow ?? false) }
    }

    // MARK: Deadline reminders

    private static var lastSignature = ""

    /// Re-creates pending deadline reminders (only when something changed). iOS allows 64 pending,
    /// and each to-do gets up to three (early, on time, after a snooze), so the soonest 18 keep the rest of the budget for leave-by alerts and the digest.
    static func scheduleReminders(_ todos: [TodoItem], leadMinutes: Int, force: Bool = false) async {
        let now = Date.now
        let upcoming = remindersOn
            ? todos.filter { !$0.done && ($0.dueAt ?? .distantPast) > now }.sorted { $0.dueAt! < $1.dueAt! }.prefix(18)
            : []
        let sig = "\(leadMinutes)|" + upcoming.map { "\($0.id)@\($0.dueAt!.timeIntervalSince1970)@\($0.title)@\($0.snoozedUntil?.timeIntervalSince1970 ?? 0)" }.joined(separator: ",")
        await updateBadge(todos)
        guard force || sig != lastSignature else { return }
        lastSignature = sig

        await removePending(prefix: "todo-")
        for t in upcoming {
            let due = t.dueAt!
            // A snoozed item stays quiet until its snooze ends.
            let quietUntil = t.snoozedUntil ?? .distantPast
            let info = ["todo_id": t.id]
            if leadMinutes > 0, let early = Calendar.current.date(byAdding: .minute, value: -leadMinutes, to: due), early > now, early > quietUntil {
                add("todo-\(t.id)-early", at: early, title: "Due \(leadText(leadMinutes)): \(t.title)", body: Fmt.dueText(due), info: info, category: Action.todoCategory)
            }
            if due > quietUntil {
                add("todo-\(t.id)-due", at: due, title: "Due now: \(t.title)", body: t.notes ?? "Mark it done or snooze it from here.", info: info, category: Action.todoCategory)
            } else {
                add("todo-\(t.id)-snooze", at: quietUntil, title: "Back on your list: \(t.title)", body: "Your snooze is over. \(Fmt.dueText(due)).", info: info, category: Action.todoCategory)
            }
        }
    }

    /// Clears a to-do's reminders from Notification Center once it's dealt with.
    static func clearDelivered(todoId: String) {
        center.removeDeliveredNotifications(withIdentifiers: ["early", "due", "snooze"].map { "todo-\(todoId)-\($0)" })
    }

    // MARK: Leave-by alerts

    /// One schedule item, from today's schedule (which has map coordinates) or the glance (which
    /// also covers tomorrow).
    struct AgendaItem: Hashable {
        var title: String
        var start: Date?
        var allDay: Bool
        var location: String?
        var leaveBy: Date?
        var lat: Double?
        var lon: Double?
        var key: String { "\(title)|\(start?.timeIntervalSince1970 ?? 0)" }
    }

    static func agenda(today: TodayData?, glance: Glance?) -> [AgendaItem] {
        var items: [String: AgendaItem] = [:]
        for e in glance?.events ?? [] {
            let a = AgendaItem(title: e.title, start: e.start, allDay: e.allDay, location: e.location, leaveBy: e.leaveBy)
            items[a.key] = a
        }
        for e in today?.schedule ?? [] {
            let a = AgendaItem(title: e.title, start: e.start, allDay: e.allDay, location: e.location, leaveBy: e.leaveBy, lat: e.lat, lon: e.lon)
            items[a.key] = a
        }
        return items.values.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    private static var lastLeaveSignature = ""

    static func scheduleLeave(_ agenda: [AgendaItem], force: Bool = false) async {
        let now = Date.now
        let trips = leaveAlertsOn ? agenda.filter { ($0.leaveBy ?? .distantPast) > now }.prefix(8) : []
        let sig = trips.map { "\($0.key)@\($0.leaveBy!.timeIntervalSince1970)@\($0.location ?? "")" }.joined(separator: ",")
        guard force || sig != lastLeaveSignature else { return }
        lastLeaveSignature = sig

        await removePending(prefix: "leave-")
        for (i, t) in trips.enumerated() {
            let leave = t.leaveBy!
            var info: [String: Any] = ["leave_title": t.title]
            if let l = t.location { info["location"] = l }
            if let lat = t.lat, let lon = t.lon { info["lat"] = lat; info["lon"] = lon }
            let starts = t.start.map { "Starts \(Fmt.time($0))" } ?? ""
            let where_ = t.location.map { " · \($0)" } ?? ""
            let early = leave.addingTimeInterval(-10 * 60)
            if early > now {
                add("leave-\(i)-early", at: early, title: "Leave in 10 min for \(t.title)", body: "Leave by \(Fmt.time(leave)). \(starts)\(where_)",
                    info: info, category: Action.leaveCategory, urgent: false)
            }
            add("leave-\(i)-now", at: leave, title: "Time to leave for \(t.title)", body: "\(starts)\(where_)".trimmingCharacters(in: .whitespaces),
                info: info, category: Action.leaveCategory, urgent: true)
        }
    }

    // MARK: Morning summary

    private static var lastDigestSignature = ""

    static func scheduleDigest(todos: [TodoItem], agenda: [AgendaItem], force: Bool = false) async {
        let cal = Calendar.current
        let now = Date.now
        let minutes = digestTime
        guard digestOn else {
            if lastDigestSignature != "off" { center.removePendingNotificationRequests(withIdentifiers: ["digest"]); lastDigestSignature = "off" }
            return
        }
        var fire = cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now)!
        if fire <= now { fire = cal.date(byAdding: .day, value: 1, to: fire)! }
        let (title, body) = digestText(for: fire, todos: todos, agenda: agenda)
        let sig = "\(fire.timeIntervalSince1970)|\(title)|\(body)"
        guard force || sig != lastDigestSignature else { return }
        lastDigestSignature = sig
        center.removePendingNotificationRequests(withIdentifiers: ["digest"])
        add("digest", at: fire, title: title, body: body, info: ["digest": true], category: nil)
    }

    static func digestText(for fire: Date, todos: [TodoItem], agenda: [AgendaItem]) -> (String, String) {
        let cal = Calendar.current
        let dayEnd = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: fire))!
        let events = agenda.filter { e in
            guard let s = e.start else { return false }
            return cal.isDate(s, inSameDayAs: fire) && (e.allDay || s >= fire.addingTimeInterval(-3600))
        }
        let open = todos.filter { !$0.done && !$0.isLocal && !$0.isSnoozed(fire) }
        let overdue = open.filter { ($0.dueAt ?? .distantFuture) < fire }
        let dueToday = open.filter { d in d.dueAt.map { $0 >= fire && $0 < dayEnd } ?? false }.sorted { $0.dueAt! < $1.dueAt! }

        var parts: [String] = []
        if let first = events.first(where: { !$0.allDay }) ?? events.first {
            var s = first.allDay ? "Today: \(first.title)" : "First up: \(first.title) at \(Fmt.time(first.start!))"
            if let leave = first.leaveBy { s += " (leave by \(Fmt.time(leave)))" }
            if events.count > 1 { s += ", then \(events.count - 1) more" }
            parts.append(s + ".")
        }
        if !dueToday.isEmpty {
            let names = dueToday.prefix(2).map(\.title).joined(separator: ", ")
            parts.append("\(dueToday.count) due today: \(names)\(dueToday.count > 2 ? " +\(dueToday.count - 2) more" : "").")
        }
        if !overdue.isEmpty { parts.append("\(overdue.count) overdue.") }
        if parts.isEmpty { parts.append("Nothing scheduled and nothing due. Enjoy the day.") }
        return ("Your \(fire.formatted(.dateTime.weekday(.wide)))", parts.joined(separator: " "))
    }

    // MARK: Urgent updates

    /// New unread high/urgent updates get an alert once. The first sync after pairing only marks
    /// what's there as seen, so you don't get a flood.
    static func announce(_ updates: [UpdateItem], quietNow: Bool) {
        var seen = Set(defaults.stringArray(forKey: "seenUpdates") ?? [])
        let baselined = defaults.bool(forKey: "updatesBaselined")
        for u in updates where !seen.contains(u.id) {
            seen.insert(u.id)
            guard baselined, updateAlertsOn, !u.read, !u.dismissed, u.level == .high || u.level == .urgent else { continue }
            let c = UNMutableNotificationContent()
            c.title = u.title
            c.body = u.body ?? ""
            // Quiet hours: only urgent updates make a sound.
            c.sound = quietNow && u.level != .urgent ? nil : .default
            c.threadIdentifier = "updates"
            c.categoryIdentifier = Action.updateCategory
            c.userInfo = ["update_id": u.id]
            if u.level == .urgent { c.interruptionLevel = .timeSensitive }
            center.add(UNNotificationRequest(identifier: "update-\(u.id)", content: c, trigger: nil))
        }
        let keep = Set(updates.map(\.id))
        defaults.set(Array(seen.intersection(keep).union(keep)), forKey: "seenUpdates")
        defaults.set(true, forKey: "updatesBaselined")
    }

    // MARK: Waiting on you

    static var askAlertsOn: Bool {
        get { defaults.object(forKey: "askAlerts") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "askAlerts") }
    }

    /// A new question or draft from your agent gets one notification, with its answers as buttons.
    /// The first sync after pairing only marks what's there as seen.
    static func announce(asks: [AskItem]) {
        registerCategories(asks: asks)
        var seen = Set(defaults.stringArray(forKey: "seenAsks") ?? [])
        let baselined = defaults.bool(forKey: "asksBaselined")
        for a in asks where !seen.contains(a.id) {
            seen.insert(a.id)
            guard baselined, askAlertsOn else { continue }
            let c = UNMutableNotificationContent()
            if a.isDraft {
                c.title = "Draft ready\(a.draft?.to.map { " to \($0)" } ?? "")"
                c.subtitle = a.title
                c.body = a.draft?.body ?? ""
            } else {
                c.title = a.title
                c.body = a.body ?? a.kindLabel
            }
            c.sound = .default
            c.threadIdentifier = "asks"
            c.categoryIdentifier = "ASK-\(a.id)"
            c.userInfo = ["ask_id": a.id, "options": a.options]
            if a.priority == "urgent" { c.interruptionLevel = .timeSensitive }
            center.add(UNNotificationRequest(identifier: "ask-\(a.id)", content: c, trigger: nil))
        }
        defaults.set(Array(seen.intersection(Set(asks.map(\.id))).union(asks.map(\.id))), forKey: "seenAsks")
        defaults.set(true, forKey: "asksBaselined")
    }

    static func clearAsk(_ id: String) {
        center.removeDeliveredNotifications(withIdentifiers: ["ask-\(id)"])
    }

    // MARK: Live Activities from your agent

    /// iOS only lets the app start a Live Activity while it's open, so a new one found in the
    /// background gets one notification. Tapping it opens the app, which puts it on the Lock Screen.
    static func announceLiveActivity(_ a: AgentLiveActivity, quietNow: Bool = false) {
        // Same key LiveActivities.syncAgent prunes once the bridge stops listing the activity.
        var announced = Set(defaults.stringArray(forKey: "agentLA.announced") ?? [])
        guard !announced.contains(a.id) else { return }
        announced.insert(a.id)
        defaults.set(Array(announced), forKey: "agentLA.announced")
        let c = UNMutableNotificationContent()
        c.title = a.title
        c.body = "Tap to add it to your Lock Screen."
        c.sound = quietNow ? nil : .default
        c.threadIdentifier = "live-activities"
        c.userInfo = ["live_activity_id": a.id]
        center.add(UNNotificationRequest(identifier: "live-activity-\(a.id)", content: c, trigger: nil))
    }

    /// Once it's on the Lock Screen, its "tap to add it" notification has done its job.
    static func clearLiveActivityNotices(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ids.map { "live-activity-\($0)" })
    }

    // MARK: Helpers

    static func sendTest() {
        let c = UNMutableNotificationContent()
        c.title = "Notifications are working"
        c.body = "This is how Fyrvakt reminders look. Deadline reminders also get Done and Snooze buttons."
        c.sound = .default
        center.add(UNNotificationRequest(identifier: "test-\(UUID().uuidString)", content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)))
    }

    private static func removePending(prefix: String) async {
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
    }

    private static func add(_ id: String, at date: Date, title: String, body: String, info: [String: Any], category: String?, urgent: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.threadIdentifier = id.hasPrefix("leave-") ? "leave" : id.hasPrefix("digest") ? "digest" : "todos"
        c.userInfo = info
        if let category { c.categoryIdentifier = category }
        if urgent { c.interruptionLevel = .timeSensitive }
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
    }

    private static func leadText(_ m: Int) -> String {
        m == 1440 ? "tomorrow" : m % 60 == 0 ? "in \(m / 60) hour\(m == 60 ? "" : "s")" : "in \(m) min"
    }

    private static func updateBadge(_ todos: [TodoItem]) async {
        let now = Date.now
        let n = todos.filter { t in
            guard !t.done, !t.isSnoozed(now), let due = t.dueAt else { return false }
            return due < now || Calendar.current.isDateInToday(due)
        }.count
        try? await center.setBadgeCount(n)
    }

    static func reset() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        center.setBadgeCount(0)
        lastSignature = ""
        lastLeaveSignature = ""
        lastDigestSignature = ""
        defaults.removeObject(forKey: "seenUpdates")
        defaults.set(false, forKey: "updatesBaselined")
        defaults.removeObject(forKey: "seenAsks")
        defaults.set(false, forKey: "asksBaselined")
    }
}

/// What happens when you tap a button on a notification (or the notification itself).
@MainActor
enum NotificationActions {
    static func handle(_ response: UNNotificationResponse) async {
        await handle(action: response.actionIdentifier, info: response.notification.request.content.userInfo,
                     replyText: (response as? UNTextInputNotificationResponse)?.userText)
    }

    static func handle(action: String, info: [AnyHashable: Any], replyText: String? = nil) async {
        let store = AppStore.current
        let todoId = info["todo_id"] as? String
        switch action {
        case LocalAlerts.Action.done:
            guard let id = todoId else { return }
            LocalAlerts.clearDelivered(todoId: id)
            await change { try await $0.updateTodo(id, done: true) }
            await LiveActivities.end(.deadline, itemId: id)
        case LocalAlerts.Action.snoozeHour:
            guard let id = todoId else { return }
            LocalAlerts.clearDelivered(todoId: id)
            await change { try await $0.updateTodo(id, snoozedUntil: .some(Date.now.addingTimeInterval(3600))) }
        case LocalAlerts.Action.snoozeTomorrow:
            guard let id = todoId else { return }
            LocalAlerts.clearDelivered(todoId: id)
            let cal = Calendar.current
            let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: .now)!)!
            await change { try await $0.updateTodo(id, snoozedUntil: .some(nine)) }
        case LocalAlerts.Action.read:
            guard let id = info["update_id"] as? String, let api = IntentSupport.api else { return }
            try? await api.update(id, "read")
            await store?.refresh()
        case LocalAlerts.Action.directions:
            let title = info["leave_title"] as? String ?? "Destination"
            let coordinate = (info["lat"] as? Double).flatMap { lat in (info["lon"] as? Double).map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
            Destination(name: info["location"] as? String ?? title, coordinate: coordinate, address: info["location"] as? String).open()
        case let a where a.hasPrefix(LocalAlerts.Action.askOption):
            guard let id = info["ask_id"] as? String, let options = info["options"] as? [String],
                  let i = Int(a.dropFirst(LocalAlerts.Action.askOption.count)), options.indices.contains(i),
                  let api = IntentSupport.api else { return }
            _ = try? await api.answerAsk(id, choice: options[i])
            await store?.refresh()
        case LocalAlerts.Action.askReply:
            // Whitespace alone isn't an answer.
            guard let id = info["ask_id"] as? String, let text = replyText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, let api = IntentSupport.api else { return }
            _ = try? await api.answerAsk(id, choice: nil, text: text)
            await store?.refresh()
        case LocalAlerts.Action.askLater:
            guard let id = info["ask_id"] as? String, let api = IntentSupport.api else { return }
            _ = try? await api.askLater(id)
            await store?.refresh()
        default:
            if let id = info["ask_id"] as? String {
                // Tapped it (or Review & send): open Today, and the draft if it is one.
                store?.tab = .today
                // On a cold launch nothing has been loaded yet, so sync first.
                await store?.refresh()
                if let ask = store?.asks.first(where: { $0.id == id }), ask.isDraft, ask.isPending { store?.reviewing = ask }
                return
            }
            // Tapped the notification itself: open the right section.
            store?.tab = todoId != nil ? .deadlines : .today
            if info["live_activity_id"] != nil {
                // A Live Activity from your agent was waiting for the app: it's open now, so syncing starts it.
                Task { await store?.refresh() }
            }
        }
    }

    #if DEBUG
    /// Development only: `-simulateAction DONE -simulateTodoId <id>` runs a notification button at launch.
    static func runSimulatedAction() async {
        let d = UserDefaults.standard
        if d.bool(forKey: "dumpNotifications") {
            // Wait for the first sync to plan everything, then list what's scheduled.
            try? await Task.sleep(for: .seconds(6))
            let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
            let lines = pending.map { r -> String in
                let when = (r.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate().map { Fmt.dueText($0) } ?? "-"
                return "\(r.identifier) | \(when) | \(r.content.categoryIdentifier) | \(r.content.title) | \(r.content.body)"
            }.sorted()
            let url = FileManager.default.temporaryDirectory.appending(path: "pending.txt")
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        guard let action = d.string(forKey: "simulateAction") else { return }
        var info: [AnyHashable: Any] = [:]
        if let id = d.string(forKey: "simulateTodoId") { info["todo_id"] = id }
        if let id = d.string(forKey: "simulateUpdateId") { info["update_id"] = id }
        await handle(action: action, info: info)
    }
    #endif

    /// Runs a to-do change, then refreshes everything that depends on it (lists, reminders, widgets).
    private static func change(_ body: (AppAPI) async throws -> TodoItem) async {
        guard let api = IntentSupport.api else { return }
        _ = try? await body(api)
        await IntentSupport.afterChange()
    }
}
