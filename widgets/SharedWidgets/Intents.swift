import AppIntents
import WidgetKit

/// "✓ Done" on a widget or Live Activity: marks the to-do done without opening the app.
/// (A LiveActivityIntent runs in the app's process, so it can also end the matching Live Activity.)
struct CompleteTodoIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark to-do done"
    static let isDiscoverable = false

    @Parameter(title: "To-do") var todoId: String

    init() {}
    init(todoId: String) { self.todoId = todoId }

    func perform() async throws -> some IntentResult {
        guard let creds = CredentialStore.load() else { return .result() }
        let api = WatchAPI(creds)
        do {
            _ = try await api.setDone(todoId, true)
        } catch WatchAPIError.unauthorized {
            CredentialStore.delete()
            GlanceCache.clear()
            WidgetCenter.shared.reloadAllTimelines()
            return .result()
        }
        // Remove it from the widget right away, even if the refresh below fails.
        if var cached = GlanceCache.load() {
            cached.todos.removeAll { $0.id == todoId }
            if cached.nextDue?.id == todoId { cached.nextDue = cached.todos.first { $0.dueAt != nil } }
            GlanceCache.save(cached)
        }
        if let fresh = try? await api.glance() { GlanceCache.save(fresh) }
        await LiveActivities.end(.deadline, itemId: todoId)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// Snoozes a to-do from a widget or the deadline Live Activity, without opening the app.
struct SnoozeTodoIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Snooze to-do"
    static let isDiscoverable = false

    @Parameter(title: "To-do") var todoId: String
    /// "tonight" (8 PM, or tomorrow 8 PM once it's evening) or "tomorrow" (8 AM).
    @Parameter(title: "Until") var preset: String

    init() {}
    init(todoId: String, preset: String = "tomorrow") {
        self.todoId = todoId
        self.preset = preset
    }

    static func until(_ preset: String, now: Date = .now) -> Date {
        let cal = Calendar.current
        if preset == "tonight" {
            let tonight = cal.date(bySettingHour: 20, minute: 0, second: 0, of: now)!
            return cal.component(.hour, from: now) >= 19 ? cal.date(byAdding: .day, value: 1, to: tonight)! : tonight
        }
        return cal.date(bySettingHour: 8, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: now)!)!
    }

    func perform() async throws -> some IntentResult {
        guard let creds = CredentialStore.load() else { return .result() }
        let api = WatchAPI(creds)
        let until = Self.until(preset)
        do {
            _ = try await api.snooze(todoId, until: until)
        } catch WatchAPIError.unauthorized {
            CredentialStore.delete()
            GlanceCache.clear()
            WidgetCenter.shared.reloadAllTimelines()
            return .result()
        }
        // Off the widget right away, even if the refresh below fails.
        if var cached = GlanceCache.load() {
            if let i = cached.todos.firstIndex(where: { $0.id == todoId }) { cached.todos[i].snoozedUntil = until }
            let now = Date.now
            cached.nextDue = cached.todos.first { !$0.done && $0.dueAt != nil && ($0.snoozedUntil.map { $0 <= now } ?? true) }
            GlanceCache.save(cached)
        }
        if let fresh = try? await api.glance() { GlanceCache.save(fresh) }
        await LiveActivities.end(.deadline, itemId: todoId)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// Pulls fresh data when you tap the refresh corner on a widget.
struct RefreshGlanceIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Fyrvakt"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        if let creds = CredentialStore.load(), let fresh = try? await WatchAPI(creds).glance() { GlanceCache.save(fresh) }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// "End" on the compass Live Activity. Runs in the app, which is already awake guiding you: ending the
/// activity is enough, because the app stops tracking your location as soon as it sees it end.
struct StopCompassIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop pointing the way"
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        #if os(iOS)
        await LiveActivities.end(.compass)
        #endif
        return .result()
    }
}
