import BackgroundTasks
import Foundation
import UserNotifications

/// Local notifications: deadline reminders for to-dos, and alerts for urgent agent updates
/// found during background refresh. These work without Apple push (free Apple ID).
@MainActor
enum Notifications {
    static let leadMinutesKey = "reminderLeadMinutes"
    private static let seenKey = "seenUpdateIds"
    private static let baselinedKey = "updatesBaselined"
    private static var lastScheduleSignature = ""

    static var leadMinutes: Int {
        UserDefaults.standard.object(forKey: leadMinutesKey) as? Int ?? 60
    }

    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// Re-creates pending reminders for open to-dos (only when something relevant changed).
    static func scheduleDeadlineReminders(for todos: [Todo], force: Bool = false) async {
        let now = Date.now
        let lead = leadMinutes
        let upcoming = todos
            .filter { !$0.done && ($0.dueAt ?? .distantPast) > now }
            .sorted { $0.dueAt! < $1.dueAt! }
            .prefix(30) // iOS keeps at most 64 pending notifications.
        let signature = "\(lead)|" + upcoming.map { "\($0.id)@\($0.dueAt!.timeIntervalSince1970)@\($0.title)" }.joined(separator: ",")

        await updateBadge(todos)
        guard force || signature != lastScheduleSignature else { return }
        lastScheduleSignature = signature

        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("todo-") })

        for todo in upcoming {
            let due = todo.dueAt!
            if lead > 0, let early = Calendar.current.date(byAdding: .minute, value: -lead, to: due), early > now {
                schedule(id: "todo-\(todo.id)-early", at: early, title: "Due \(leadText(lead)): \(todo.title)",
                         body: DueText.text(for: due), todoId: todo.id)
            }
            schedule(id: "todo-\(todo.id)-due", at: due, title: "Due now: \(todo.title)",
                     body: todo.notes ?? "Open Instinct to check it off.", todoId: todo.id)
        }
    }

    private static func schedule(id: String, at date: Date, title: String, body: String, todoId: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "todos"
        content.userInfo = ["todo_id": todoId]
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let request = UNNotificationRequest(identifier: id, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    private static func leadText(_ minutes: Int) -> String {
        switch minutes {
        case 1440: "tomorrow"
        case let m where m % 60 == 0: "in \(m / 60) hour\(m == 60 ? "" : "s")"
        default: "in \(minutes) min"
        }
    }

    /// App icon badge = overdue + due-today open to-dos.
    private static func updateBadge(_ todos: [Todo]) async {
        let count = todos.filter { t in
            guard !t.done, let due = t.dueAt else { return false }
            return due < .now || Calendar.current.isDateInToday(due)
        }.count
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }

    /// Posts a local alert for each new, unread high/urgent update. On first sync after pairing,
    /// existing updates are just marked seen so you don't get a flood.
    static func announceNewUpdates(_ updates: [LiveUpdate], postAlerts: Bool) {
        let defaults = UserDefaults.standard
        var seen = Set(defaults.stringArray(forKey: seenKey) ?? [])
        let baselined = defaults.bool(forKey: baselinedKey)
        for update in updates where !seen.contains(update.id) {
            seen.insert(update.id)
            guard baselined, postAlerts, !update.read, update.priority == .high || update.priority == .urgent else { continue }
            let content = UNMutableNotificationContent()
            content.title = update.title
            content.body = update.body ?? ""
            content.sound = .default
            content.threadIdentifier = "updates"
            content.userInfo = ["update_id": update.id]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "update-\(update.id)", content: content, trigger: nil))
        }
        // Keep the most recent ids only.
        let keep = Set(updates.map(\.id))
        defaults.set(Array(seen.filter { keep.contains($0) }.union(keep)), forKey: seenKey)
        defaults.set(true, forKey: baselinedKey)
    }

    static func reset() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        center.setBadgeCount(0)
        lastScheduleSignature = ""
        UserDefaults.standard.removeObject(forKey: seenKey)
        UserDefaults.standard.set(false, forKey: baselinedKey)
    }
}

enum BackgroundRefresh {
    static let identifier = "com.instinct.refresh"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    static func run() async {
        schedule()
        await AppModel.shared.refresh(fromBackground: true)
    }
}
