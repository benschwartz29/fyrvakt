import AppIntents
import CoreLocation
import Foundation
import WidgetKit

// Siri, Shortcuts, Spotlight and the Action button: "Add a to-do in Fyrvakt", "What's next in Fyrvakt"…

/// Shared by Siri intents and notification buttons: they can run while the app's screens are closed.
@MainActor
enum IntentSupport {
    static var api: AppAPI? { (AppStore.current?.creds ?? AppStore.storedCreds()).map(AppAPI.init) }

    static func requireAPI() throws -> AppAPI {
        guard let api else { throw IntentFailure("Open Fyrvakt and pair it first.") }
        return api
    }

    /// After a change made outside the screens: refresh lists, reminders and widgets.
    static func afterChange() async {
        if let store = AppStore.current, store.isPaired {
            await store.refresh()
            return
        }
        guard let api else { return }
        async let todos = try? api.todos()
        async let today = try? api.today()
        async let settings = try? api.settings()
        let (l, t, s) = await (todos, today, settings)
        if let l { await LocalAlerts.plan(todos: l, today: t, glance: GlanceCache.load(), settings: s) }
        if let c = AppStore.storedCreds(), let g = try? await WatchAPI(c).glance() { GlanceCache.save(g) }
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }

    static func from(_ error: Error) -> IntentFailure {
        if let f = error as? IntentFailure { return f }
        return IntentFailure((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}

struct AddTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a To-Do"
    static let description = IntentDescription("Adds a to-do to Fyrvakt. Say a time like “tomorrow at 5pm” and it becomes the deadline; add “!” for high priority or “!!” for urgent.")

    @Parameter(title: "To-do", requestValueDialog: "What do you need to do?")
    var text: String

    @Parameter(title: "Due")
    var due: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to Fyrvakt") { \.$due }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let api = try IntentSupport.requireAPI()
            var (title, priority) = SmartCapture.priority(text)
            var when = due
            if when == nil, let p = SmartCapture.parse(title) {
                title = p.title
                when = p.due
            }
            let todo = try await api.createTodo(title: title, due: when, priority: priority ?? .normal)
            await IntentSupport.afterChange()
            let dueText = todo.dueAt.map { ", due \(Fmt.dueText($0))" } ?? ""
            return .result(dialog: "Added “\(todo.title)”\(dueText).")
        } catch { throw IntentFailure.from(error) }
    }
}

struct AddNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Send a Note to your agent"
    static let description = IntentDescription("Sends your agent a note to act on, like “book a haircut for next week”.")

    @Parameter(title: "Note", requestValueDialog: "What should I tell your agent?")
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            _ = try await IntentSupport.requireAPI().createNote(text, due: nil)
            return .result(dialog: "Sent to your agent.")
        } catch { throw IntentFailure.from(error) }
    }
}

struct WhatsNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Next"
    static let description = IntentDescription("Tells you what's next on your schedule and your next deadline.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let creds = AppStore.current?.creds ?? AppStore.storedCreds() else { throw IntentFailure("Open Fyrvakt and pair it first.") }
        let g: Glance
        do { g = try await WatchAPI(creds).glance() } catch {
            guard let cached = GlanceCache.load() else { throw IntentFailure.from(error) }
            g = cached
        }
        GlanceCache.save(g)
        return .result(dialog: "\(Self.summary(g))")
    }

    static func summary(_ g: Glance, now: Date = .now) -> String {
        var parts: [String] = []
        if let e = g.nextEvent, let start = e.start {
            if start <= now {
                parts.append("You're in \(e.title)\(e.end.map { " until \(Fmt.time($0))" } ?? "").")
            } else {
                var s = "Next up: \(e.title) at \(Fmt.time(start))"
                if let leave = e.leaveBy, leave > now { s += ". Leave by \(Fmt.time(leave))" }
                parts.append(s + ".")
            }
        }
        if let t = g.nextDue, let due = t.dueAt {
            let when = Fmt.dueText(due, now: now)
            // "Today 9:00 PM" → "today 9:00 PM" mid-sentence.
            let phrase = when.prefix(1).lowercased() + when.dropFirst()
            parts.append(due < now ? "“\(t.title)” is overdue." : "Next deadline: \(t.title), \(phrase).")
        }
        if g.overdueCount > 1 { parts.append("\(g.overdueCount) things are overdue.") }
        if let r = g.ride, r.open { parts.append("Your ride home: \(r.label.lowercased()).") }
        return parts.isEmpty ? "Nothing coming up. You're all caught up." : parts.joined(separator: " ")
    }
}

struct GetMeHomeIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Me Home"
    static let description = IntentDescription("Asks your agent to get you home (it confirms first).")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let api = try IntentSupport.requireAPI()
        if #available(iOS 18, macOS 15, *) {
            try await requestConfirmation(actionName: .send, dialog: "Ask your agent to get you home?")
        } else {
            try await requestConfirmation(result: .result(dialog: "Ask your agent to get you home?"), confirmationActionName: .send)
        }
        var pickup: (lat: Double, lon: Double, accuracy: Double)?
        if Prefs.shareRideLocation, let loc = CLLocationManager().location, Date.now.timeIntervalSince(loc.timestamp) < 600 {
            pickup = (loc.coordinate.latitude, loc.coordinate.longitude, loc.horizontalAccuracy)
        }
        do {
            _ = try await api.getMeHome(pickup: pickup)
        } catch { throw IntentFailure.from(error) }
        await IntentSupport.afterChange()
        return .result(dialog: "Sent. Your agent is on it.")
    }
}

struct OpenDeadlinesIntent: AppIntent {
    static let title: LocalizedStringResource = "Show My Deadlines"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppStore.current?.tab = .deadlines
        return .result()
    }
}

struct InstinctShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTodoIntent(), phrases: [
            "Add a to-do in \(.applicationName)",
            "Add a to do in \(.applicationName)",
            "Add to \(.applicationName)",
            "Remind me in \(.applicationName)",
        ], shortTitle: "Add To-Do", systemImageName: "plus.circle")
        AppShortcut(intent: WhatsNextIntent(), phrases: [
            "What's next in \(.applicationName)",
            "What's my day in \(.applicationName)",
            "Ask \(.applicationName) what's next",
        ], shortTitle: "What's Next", systemImageName: "light.beacon.max")
        AppShortcut(intent: GetMeHomeIntent(), phrases: [
            "Get me home with \(.applicationName)",
            "\(.applicationName) get me home",
        ], shortTitle: "Get Me Home", systemImageName: "house.fill")
        AppShortcut(intent: AddNoteIntent(), phrases: [
            "Send a note to \(.applicationName)",
            "Tell \(.applicationName) something",
        ], shortTitle: "Note to your agent", systemImageName: "note.text")
        AppShortcut(intent: MarkTodoDoneIntent(), phrases: [
            "Mark a to-do done in \(.applicationName)",
            "Check off \(\.$todo) in \(.applicationName)",
        ], shortTitle: "Mark Done", systemImageName: "checkmark.circle")
        AppShortcut(intent: SnoozeTodoEntityIntent(), phrases: [
            "Snooze a to-do in \(.applicationName)",
            "Snooze \(\.$todo) in \(.applicationName)",
        ], shortTitle: "Snooze", systemImageName: "moon.zzz")
        AppShortcut(intent: OpenDeadlinesIntent(), phrases: [
            "Show my deadlines in \(.applicationName)",
            "Open my \(.applicationName) deadlines",
        ], shortTitle: "Deadlines", systemImageName: "checklist")
    }
}
