#if os(iOS)
import ActivityKit
#endif
import CoreLocation
import Foundation
import Observation
import WidgetKit

enum AppTab: Hashable { case today, deadlines, week, workspace, map, makerspace, agents, activity, settings }

/// Everything the native app knows and does. Lives on the main actor; network calls are async.
@MainActor
@Observable
final class AppStore {
    // Pairing
    private(set) var creds = AppStore.storedCreds()
    private(set) var pairCode: String?
    var pairError: String?
    private var pairTask: Task<Void, Never>?
    private var pairGen = 0

    // Data
    private(set) var today: TodayData?
    /// False until the first refresh after launch has finished, so screens can tell "not loaded yet" from "empty".
    private(set) var hasLoaded = false
    private(set) var todos: [TodoItem] = []
    private(set) var rides: [RideItem] = []
    private(set) var notes: [NoteItem] = []
    private(set) var asks: [AskItem] = []
    private(set) var alerts: [WatchAlert] = []
    /// Saved places, where you parked, and pins from Instinct.
    private(set) var mapPlaces: [MapPlaceItem] = []
    private(set) var projects: [ProjectItem] = []
    /// The Activity sheet (requests, projects, shared captures).
    var showingActivity = false
    var activitySection: ActivityHub.Section = .requests
    /// A schedule item being edited (or a conflict being settled).
    var editingEvent: EventItem?
    /// Answered here, still inside the Undo window (or not confirmed by the bridge yet).
    private var answering: Set<String> = []
    /// The draft open in the review sheet.
    var reviewing: AskItem?
    private(set) var week: WeekData?
    private(set) var settings: AppSettings?
    private(set) var devices: [PairedDevice] = []
    private(set) var lastSync: Date?
    var error: String?
    var tab: AppTab = ThemeStore.initialTab
    var confirmRide = false
    /// iPhone: Settings opens as a sheet from the gear on Today (the tab bar holds five tabs).
    var showingSettings = false
    /// Opens Plan from text (the Mac menu command).
    var planRequest = false
    /// The Live Activity studio (presets and the builder) opened from Today.
    var showingLiveStudio = false
    /// Workspace moved out of the tab bar (Makerspace took its place): it opens full screen from Today.
    var showingWorkspace = false
    /// A running Live Activity being changed. Shown from the app's root so a refresh can't close it.
    var editingLive: AgentLiveActivity?
    /// Set when the compass Live Activity was tapped: the map opens the full compass if it's still guiding.
    var openCompass = false
    var busy = false
    var toast: Toast?
    /// The to-do being added or edited: one sheet for the whole app (Deadlines, Week, ⌘N, quick actions).
    var editing: TodoDraft?
    /// Asks the Today capture box to take focus (from a Home Screen quick action or a menu command).
    var captureRequest: CaptureRequest?
    /// True while queued items are being sent (see flushOutbox).
    private var flushingOutbox = false
    /// Things made while offline; sent as soon as the bridge is reachable again.
    private(set) var outbox: [PendingAction] = Outbox.load()
    /// Deletes wait a few seconds so they can be undone.
    private var pendingDeletes: [String: Task<Void, Never>] = [:]
    /// The store the app is running with, for Siri intents and notification buttons.
    static weak var current: AppStore?
    /// Bumped when Live Activities change so their buttons redraw.
    var activityTick = 0
    var autoLeave: Bool = UserDefaults(suiteName: Config.appGroup)?.bool(forKey: "autoLeaveActivity") ?? false {
        didSet { UserDefaults(suiteName: Config.appGroup)?.set(autoLeave, forKey: "autoLeaveActivity") }
    }
    /// Your agent's active Live Activities (from the latest glance), for Today and Settings.
    private(set) var agentActivities: [AgentLiveActivity] = AppStore.activeAgentActivities(GlanceCache.load())
    /// Removed here but maybe not on the bridge yet: kept hidden so they don't flicker back.
    private var removedAgentActivities: Set<String> = []
    /// "Let your agent add Live Activities" (on unless you turn it off).
    var agentActivitiesAllowed: Bool = UserDefaults(suiteName: Config.appGroup)?.object(forKey: "agentLiveActivities") as? Bool ?? true {
        didSet {
            UserDefaults(suiteName: Config.appGroup)?.set(agentActivitiesAllowed, forKey: "agentLiveActivities")
            Task {
                // Off: take them down now. On: put the active ones back up (the app is open).
                if agentActivitiesAllowed { await refresh() } else { await LiveActivities.endAllAgent() }
                activityTick += 1
            }
        }
    }

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let text: String
        var undo: (@MainActor () -> Void)?
        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    private var pollTask: Task<Void, Never>?
    private var generation = 0
    let location = LocationService()

    var isPaired: Bool { creds != nil }

    /// Saved credentials, but only if they're for the bridge this build talks to
    /// (a key from a test bridge is never sent anywhere else, and vice versa).
    static func storedCreds() -> Credentials? {
        guard let c = CredentialStore.load() else { return nil }
        // Ignored (not deleted): it may belong to another build of the app.
        guard c.serverURL.host() == Config.server.host(), c.serverURL.port == Config.server.port else { return nil }
        return c
    }
    private var api: AppAPI? { creds.map(AppAPI.init) }

    init() {
        if let snap = Snapshot.load() {
            today = snap.today
            todos = snap.todos + outbox.compactMap(\.placeholder)
        }
        AppStore.current = self
        #if os(iOS)
        // Turning Live Activities off in iOS Settings ends them all: note it, so they don't look swiped away.
        Task {
            for await on in ActivityAuthorizationInfo().activityEnablementUpdates where !on {
                LiveActivities.noteActivitiesDisabled()
            }
        }
        #endif
    }

    // MARK: - Pairing

    /// Shows a code to approve in the Instinct web app (Settings → Apple Watch & widgets).
    func startPairing() {
        guard pairTask == nil, !isPaired, !Config.needsBridge else { return }
        pairGen += 1
        let gen = pairGen
        pairTask = Task { [weak self] in
            // A newer attempt (after the bridge address changed) may have replaced this one.
            defer { if self?.pairGen == gen { self?.pairTask = nil } }
            while !Task.isCancelled, let self, !self.isPaired {
                do {
                    let start = try await WatchAPI(base: Config.server).startPairing(deviceName: "\(Platform.deviceName) (Fyrvakt app)")
                    self.pairCode = start.code
                    self.pairError = nil
                    if try await self.waitForApproval(start) { return }
                } catch {
                    self.pairError = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func waitForApproval(_ start: WatchAPI.PairStart) async throws -> Bool {
        let client = WatchAPI(base: Config.server)
        let deadline = Date.now.addingTimeInterval(min(max(start.expiresAt.timeIntervalSinceNow, 60), 600))
        while !Task.isCancelled, Date.now < deadline {
            try await Task.sleep(for: .seconds(max(2, start.intervalSeconds)))
            do {
                let r = try await client.poll(secret: start.pollSecret)
                if r.status == "approved", let token = r.token, let id = r.deviceId {
                    try finishPairing(Credentials(serverURL: Config.server, token: token, deviceId: id))
                    return true
                }
                pairError = nil
            } catch WatchAPIError.expired {
                return false
            } catch {
                pairError = "Waiting for connection… (\(error.localizedDescription))"
            }
        }
        return false
    }

    /// Or pair with a one-time code from `npm run pair` on your computer.
    /// Points pairing at a different bridge (or back to the default with nil), then starts over.
    func useBridge(_ raw: String?) throws {
        if let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            let url = try WatchAPI.validate(raw)
            UserDefaults.standard.set(url.absoluteString, forKey: "bridgeURL")
        } else {
            UserDefaults.standard.removeObject(forKey: "bridgeURL")
        }
        pairTask?.cancel()
        pairTask = nil
        pairCode = nil
        pairError = nil
        startPairing()
    }

    func pair(withCode code: String) async {
        do {
            try finishPairing(try await WatchAPI.pairWithCode(code, name: "\(Platform.deviceName) (Fyrvakt app)"))
        } catch {
            pairError = error.localizedDescription
        }
    }

    private func finishPairing(_ c: Credentials) throws {
        try CredentialStore.save(c)
        LocalAlerts.reset()
        creds = c
        pairCode = nil
        pairError = nil
        pairTask?.cancel()
        Platform.success()
        Task {
            await refresh(full: true)
            await LocalAlerts.requestPermission()
        }
    }

    func unpair() async {
        var serverError: String?
        do { try await api?.unpair() } catch {
            serverError = "Removed from this \(Platform.kind), but the bridge couldn't be reached. Remove it under Paired devices on another device to be sure."
        }
        signOut()
        pairError = serverError
    }

    private func signOut() {
        generation += 1
        stopPolling()
        Task {
            await LiveActivities.end()
            await LiveActivities.endAllAgent()
        }
        CredentialStore.delete()
        GlanceCache.clear()
        Snapshot.clear()
        Task { await TodoSpotlight.clear() }
        LocalAlerts.reset()
        pendingDeletes.values.forEach { $0.cancel() }
        pendingDeletes = [:]
        outbox = []
        Outbox.save([])
        WidgetCenter.shared.reloadAllTimelines()
        creds = nil
        today = nil
        todos = []
        rides = []
        notes = []
        asks = []
        alerts = []
        mapPlaces = []
        week = nil
        settings = nil
        devices = []
        agentActivities = []
        removedAgentActivities = []
        lastSync = nil
        error = nil
        startPairing()
    }

    // MARK: - Sync

    func startPolling() {
        guard isPaired, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            await self?.refresh(full: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                await self?.refresh()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// `full` also reloads settings and devices (less often needed).
    func refresh(full: Bool = false) async {
        // Captured once: a sign-out during one of the awaits below clears `creds`.
        guard let creds else { return }
        let api = AppAPI(creds: creds)
        let gen = generation
        do {
            await flushOutbox(api)
            async let t = api.today()
            async let l = api.todos()
            async let r = api.rides()
            async let n = api.notes()
            let (newToday, newTodos, newRides, newNotes) = try await (t, l, r, n)
            guard gen == generation else { return }
            today = newToday
            todos = merged(newTodos)
            hasLoaded = true
            rides = newRides
            notes = newNotes
            lastSync = .now
            error = nil
            // Newer bridge features: an older bridge without them leaves these empty.
            if let a = try? await api.asks(), gen == generation { asks = a }
            if let a = try? await api.alerts(), gen == generation { alerts = a }
            if let p = try? await api.mapPlaces(), gen == generation { mapPlaces = p }
            if let p = try? await api.projects(), gen == generation { projects = p }
            #if os(iOS)
            await CaptureOutbox.flush() // shares that couldn't upload from the share sheet
            #endif
            LocalAlerts.announce(asks: asks.filter(\.isPending)) // includes ones being answered: a restored answer mustn't look new
            Snapshot.save(today: newToday, todos: newTodos)
            if full || settings == nil {
                settings = try? await api.settings()
                #if os(iOS)
                pushTheme() // the watch follows this phone's accent
                #endif
            }
            if tab == .week, let start = week?.start { await loadWeek(start) }
            // Signed out while waiting: stop here (each check below is after an await).
            guard gen == generation else { return }
            // Keep widgets and Live Activities in step.
            let g = try? await WatchAPI(creds).glance()
            guard gen == generation else { return }
            if let g {
                GlanceCache.save(g)
                WidgetCenter.shared.reloadAllTimelines()
                await LiveActivities.sync(with: g)
                guard gen == generation else { return }
                LiveActivities.autoStartLeave(g)
                await syncAgentActivities(g, api, canStart: Platform.isForeground && gen == self.generation)
                activityTick += 1
            }
            guard gen == generation else { return }
            // Reminders, leave-by alerts, the morning summary and urgent-update alerts.
            await LocalAlerts.plan(todos: todos, today: newToday, glance: g ?? GlanceCache.load(), settings: settings)
            #if os(iOS)
            QuickActions.update(todos)
            #endif
            await TodoSpotlight.reindex(todos)
        } catch WatchAPIError.unauthorized {
            guard gen == generation else { return }
            signOut()
            pairError = "This \(Platform.kind) was unpaired. Pair it again to keep getting updates."
        } catch {
            guard gen == generation else { return }
            hasLoaded = true
            self.error = lastSync == nil && today != nil
                ? "You're offline — showing your last saved day."
                : error.localizedDescription
        }
    }

    func loadWeek(_ start: String? = nil) async {
        guard let api else { return }
        do { week = try await api.week(start: start ?? week?.start ?? Fmt.localDate()) } catch { report(error) }
    }

    func loadProjects() async {
        guard let api else { return }
        if let p = try? await api.projects() { projects = p }
    }

    func cancelProject(_ id: String) async {
        guard let api else { return }
        do {
            let p = try await api.cancelProject(id)
            if let i = projects.firstIndex(where: { $0.id == id }) { projects[i] = p }
            show("Asked your agent to stop")
        } catch { report(error) }
    }

    func deleteCapture(_ id: String) async {
        guard let api else { return }
        do { try await api.deleteCapture(id); show("Deleted") } catch { report(error) }
    }

    func loadDevices() async {
        guard let api else { return }
        devices = (try? await api.devices()) ?? devices
    }

    private func report(_ error: Error) {
        if case WatchAPIError.unauthorized = error {
            signOut()
            pairError = "This \(Platform.kind) was unpaired. Pair it again to keep getting updates."
        } else {
            self.error = error.localizedDescription
        }
    }

    func show(_ text: String, undo: (@MainActor () -> Void)? = nil) {
        toast = Toast(text: text, undo: undo)
    }

    // MARK: - To-dos

    func toggle(_ todo: TodoItem) async {
        guard !todo.isLocal else { return show("This one syncs when you're back online") }
        guard let i = todos.firstIndex(where: { $0.id == todo.id }) else { return }
        let done = !todo.done
        todos[i].done = done
        todos[i].completedAt = done ? .now : nil
        if done { Platform.tap() }
        if done {
            show("Done: \(todo.title)") { [weak self] in Task { await self?.setDone(todo.id, false) } }
        }
        await setDone(todo.id, done)
    }

    private func setDone(_ id: String, _ done: Bool) async {
        guard let api else { return }
        if let i = todos.firstIndex(where: { $0.id == id }) {
            todos[i].done = done
            todos[i].completedAt = done ? .now : nil
        }
        if done { LocalAlerts.clearDelivered(todoId: id) }
        do {
            replace(try await api.updateTodo(id, done: done))
            if done { await LiveActivities.end(.deadline, itemId: id) }
        } catch where Self.isOffline(error) {
            // Keep the check mark; it's sent when the connection is back.
            queue(PendingAction(kind: .done, todoId: id, done: done))
        } catch {
            report(error)
            await refresh()
        }
        await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
    }

    func save(_ draft: TodoDraft) async -> Bool {
        guard let api else { return false }
        do {
            let due: Date?? = draft.hasDeadline ? .some(draft.due) : .some(nil)
            if let id = draft.todoId {
                replace(try await api.updateTodo(id, title: draft.title, notes: .some(draft.notes.isEmpty ? nil : draft.notes), due: due, priority: draft.priority))
            } else {
                todos.append(try await api.createTodo(title: draft.title, notes: draft.notes, due: draft.hasDeadline ? draft.due : nil, priority: draft.priority))
            }
            await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Removes it right away but only tells the bridge after a few seconds, so Undo really undoes.
    func delete(_ todo: TodoItem) async {
        if todo.isLocal {
            outbox.removeAll { $0.placeholder?.id == todo.id }
            Outbox.save(outbox)
            todos.removeAll { $0.id == todo.id }
            return
        }
        guard let i = todos.firstIndex(where: { $0.id == todo.id }) else { return }
        let removed = todos.remove(at: i)
        LocalAlerts.clearDelivered(todoId: todo.id)
        pendingDeletes[todo.id]?.cancel()
        pendingDeletes[todo.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            await self?.commitDelete(todo.id)
        }
        show("Deleted “\(todo.title)”") { [weak self] in
            guard let self, let pending = self.pendingDeletes.removeValue(forKey: removed.id) else { return }
            pending.cancel()
            self.todos.insert(removed, at: min(i, self.todos.count))
            Task { await LocalAlerts.scheduleReminders(self.todos, leadMinutes: self.settings?.reminderLeadMinutes ?? 60) }
        }
        await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
    }

    private func commitDelete(_ id: String) async {
        // Only remove the entry here: cancelling it would cancel this very call before the DELETE is sent.
        guard pendingDeletes.removeValue(forKey: id) != nil, let api else { return }
        do { try await api.deleteTodo(id) } catch {
            report(error)
            await refresh()
        }
    }

    /// Sends deletes still inside their Undo window (when the app goes to the background or quits).
    func flushPendingDeletes() async {
        for id in Array(pendingDeletes.keys) {
            pendingDeletes[id]?.cancel()
            await commitDelete(id)
        }
    }

    var overdue: [TodoItem] { todos.filter { $0.isOverdue() && !$0.isSnoozed() && !$0.isLocal } }

    /// Moves every overdue to-do to tomorrow, keeping its time of day. Undo puts them back.
    func moveOverdueToTomorrow() async {
        guard let api else { return }
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: .now)!
        let moves: [(id: String, from: Date, to: Date)] = overdue.compactMap { t in
            guard let due = t.dueAt else { return nil }
            let c = cal.dateComponents([.hour, .minute], from: due)
            return (t.id, due, cal.date(bySettingHour: c.hour ?? 9, minute: c.minute ?? 0, second: 0, of: tomorrow)!)
        }
        guard !moves.isEmpty else { return }
        await apply(moves.map { ($0.id, $0.to) }, api)
        show("Moved \(moves.count) to tomorrow") { [weak self] in
            guard let self else { return }
            Task { await self.apply(moves.map { ($0.id, $0.from) }, api) }
        }
    }

    private func apply(_ dues: [(String, Date)], _ api: AppAPI) async {
        for (id, due) in dues { if let i = todos.firstIndex(where: { $0.id == id }) { todos[i].dueAt = due } }
        let results = await withTaskGroup(of: TodoItem?.self) { group in
            for (id, due) in dues { group.addTask { try? await api.updateTodo(id, due: .some(due)) } }
            var out: [TodoItem] = []
            for await r in group { if let r { out.append(r) } }
            return out
        }
        results.forEach(replace)
        if results.count < dues.count { error = "Some deadlines couldn't be moved. Pull to refresh and try again." }
        await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
    }

    func snooze(_ todo: TodoItem, until: Date?) async {
        guard let api else { return }
        do {
            replace(try await api.updateTodo(todo.id, snoozedUntil: .some(until)))
            if let until {
                show("Snoozed until \(Fmt.dueText(until))") { [weak self] in Task { await self?.snooze(todo, until: nil) } }
            }
            await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
        } catch { report(error) }
    }

    private func replace(_ t: TodoItem) {
        if let i = todos.firstIndex(where: { $0.id == t.id }) { todos[i] = t } else { todos.append(t) }
    }

    // MARK: - Offline

    /// True when the request never reached the bridge (no signal, airplane mode, Wi-Fi without
    /// internet), so it's safe to send again later without making a duplicate.
    static func isOffline(_ error: Error) -> Bool {
        guard case WatchAPIError.network(let e) = error, let u = e as? URLError else { return false }
        return [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .dataNotAllowed, .internationalRoamingOff].contains(u.code)
    }

    private func queue(_ action: PendingAction) {
        if action.kind == .done, let i = outbox.firstIndex(where: { $0.kind == .done && $0.todoId == action.todoId }) {
            // Checked, then unchecked again while offline: nothing to send.
            outbox.remove(at: i)
        } else {
            outbox.append(action)
        }
        Outbox.save(outbox)
        show(action.kind == .note ? "Offline: the note sends when you're back" : "Offline: saved, syncs when you're back")
    }

    /// Sends what was saved offline, oldest first. Stops at the first failure caused by still
    /// being offline; drops anything the bridge refuses (for example a to-do deleted elsewhere).
    private func flushOutbox(_ api: AppAPI) async {
        // Two overlapping refreshes must not both send the same queued item.
        guard !outbox.isEmpty, !flushingOutbox else { return }
        flushingOutbox = true
        defer { flushingOutbox = false }
        var sent = 0
        for action in outbox {
            do {
                switch action.kind {
                // The queued item's id goes along: if the first try reached the bridge but the answer was lost, this one won't add a copy.
                case .todo: _ = try await api.createTodo(title: action.text ?? "", due: action.due, priority: PriorityLevel(action.priority ?? "normal"), requestId: "outbox-\(action.id.uuidString)")
                case .note: _ = try await api.createNote(action.text ?? "", due: action.due, requestId: "outbox-\(action.id.uuidString)")
                case .done: if let id = action.todoId { _ = try await api.updateTodo(id, done: action.done ?? true) }
                }
                sent += 1
                outbox.removeAll { $0.id == action.id }
            } catch {
                // Only a refusal (4xx) means the item is bad; anything else (timeout, offline, 5xx) is kept and retried.
                guard case WatchAPIError.server = error else { break }
                outbox.removeAll { $0.id == action.id }
            }
        }
        Outbox.save(outbox)
        if sent > 0 { show("Back online: synced \(sent) saved item\(sent == 1 ? "" : "s")") }
    }

    /// Server list + what's still waiting to be sent, minus deletes still inside their Undo window.
    private func merged(_ server: [TodoItem]) -> [TodoItem] {
        var list = server.filter { pendingDeletes[$0.id] == nil }
        for a in outbox where a.kind == .done {
            if let i = list.firstIndex(where: { $0.id == a.todoId }) {
                list[i].done = a.done ?? true
                list[i].completedAt = list[i].done ? a.created : nil
            }
        }
        return list + outbox.compactMap(\.placeholder)
    }

    // MARK: - Quick capture

    func capture(_ text: String, asNote: Bool, due: Date?, detectDate: Bool = true) async -> Bool {
        guard let api else { return false }
        var title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        var priority: PriorityLevel?
        if !asNote {
            let p = SmartCapture.priority(title)
            title = p.title
            priority = p.priority
        }
        var when = due
        if when == nil, detectDate, let p = SmartCapture.parse(title) {
            title = p.title
            when = p.due
        }
        do {
            if asNote {
                notes.insert(try await api.createNote(title, due: when), at: 0)
                show("Note sent to your agent")
            } else {
                todos.append(try await api.createTodo(title: title, due: when, priority: priority ?? .normal))
                show(priority.map { "Added as \($0.label.lowercased()) priority" } ?? "Added to Deadlines")
                await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
            }
            return true
        } catch where Self.isOffline(error) {
            let action = PendingAction(kind: asNote ? .note : .todo, text: title, due: when, priority: priority?.rawValue)
            if let p = action.placeholder { todos.append(p) }
            queue(action)
            await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60)
            return true
        } catch {
            report(error)
            return false
        }
    }

    func deleteNote(_ n: NoteItem) async {
        notes.removeAll { $0.id == n.id }
        try? await api?.deleteNote(n.id)
    }

    // MARK: - Waiting on you

    /// Pending asks you haven't set aside with Later (or answered here a moment ago).
    var pendingAsks: [AskItem] {
        asks.filter { $0.isPending && !$0.isSnoozed() && !answering.contains($0.id) }
            .sorted { a, b in
                let ua = a.priority == "urgent", ub = b.priority == "urgent"
                if ua != ub { return ua }
                return a.createdAt > b.createdAt // newest first within each group
            }
    }
    var snoozedAsks: [AskItem] { asks.filter { $0.isPending && $0.isSnoozed() && !answering.contains($0.id) } }

    /// Sends your answer after a few seconds so Undo really undoes (a sent email can't be unsent).
    func answer(_ ask: AskItem, choice: String?, text: String? = nil, subject: String? = nil, body: String? = nil, label: String) {
        guard let api else { return }
        answering.insert(ask.id)
        LocalAlerts.clearAsk(ask.id)
        Platform.tap()
        let send = Task { [weak self] in
            // The Undo toast stays up for 8 seconds; sending any earlier would make Undo a lie.
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            do {
                let updated = try await api.answerAsk(ask.id, choice: choice, text: text, subject: subject, body: body)
                guard let self else { return }
                if let i = self.asks.firstIndex(where: { $0.id == ask.id }) { self.asks[i] = updated }
                self.answering.remove(ask.id)
            } catch {
                guard let self else { return }
                self.answering.remove(ask.id)
                self.report(error)
                await self.refresh()
            }
        }
        show(label) { [weak self] in
            send.cancel()
            self?.answering.remove(ask.id)
        }
    }

    func later(_ ask: AskItem) async {
        guard let api else { return }
        answering.insert(ask.id)
        LocalAlerts.clearAsk(ask.id)
        do {
            let updated = try await api.askLater(ask.id)
            if let i = asks.firstIndex(where: { $0.id == ask.id }) { asks[i] = updated }
            show("Later: back \(Fmt.dueText(updated.snoozedUntil ?? .now))")
        } catch { report(error) }
        answering.remove(ask.id)
    }

    // MARK: - Places on the map

    /// Saves a place (or where you parked). Returns an error to show, or nil.
    func saveMapPlace(_ body: [String: Any]) async -> String? {
        guard let api else { return "Not paired" }
        do {
            let p = try await api.saveMapPlace(body)
            if p.isParking { mapPlaces.removeAll(where: \.isParking) }
            mapPlaces.removeAll { $0.id == p.id }
            mapPlaces.insert(p, at: 0)
            Platform.success()
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            if case WatchAPIError.unauthorized = error { report(error) }
            return error.localizedDescription
        }
    }

    func updateMapPlace(_ p: MapPlaceItem, _ body: [String: Any]) async -> String? {
        guard let api else { return "Not paired" }
        do {
            let updated = try await api.updateMapPlace(p.id, body)
            if let i = mapPlaces.firstIndex(where: { $0.id == p.id }) { mapPlaces[i] = updated }
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            return error.localizedDescription
        }
    }

    /// Keeps a pin from Instinct as one of your own places.
    func keepMapPlace(_ p: MapPlaceItem) async {
        guard let api else { return }
        do {
            let kept = try await api.keepMapPlace(p.id)
            if let i = mapPlaces.firstIndex(where: { $0.id == p.id }) { mapPlaces[i] = kept }
            show("Kept “\(p.label)”")
        } catch { report(error) }
    }

    func conditions(near c: CLLocationCoordinate2D) async -> Conditions? {
        guard let api else { return nil }
        return try? await api.conditions(lat: c.latitude, lon: c.longitude)
    }

    func railStations() async -> RailLine? { try? await api?.railStations() }
    func railBoard(_ slug: String, direction: String?, limit: Int = 8) async -> RailBoard? { try? await api?.railBoard(slug, direction: direction, limit: limit) }
    func railDay(_ slug: String, date: String) async -> RailDay? { try? await api?.railDay(slug, date: date) }

    private var lastLegs: (key: String, at: Date)?
    /// Sends today's legs (only when something changed, or every 10 minutes).
    func uploadTravelLegs(_ legs: [[String: Any]], key: String, date: String) async {
        guard let api, !legs.isEmpty else { return }
        if let last = lastLegs, last.key == key, Date.now.timeIntervalSince(last.at) < 600 { return }
        do {
            try await api.uploadTravelLegs(date: date, legs: legs)
            lastLegs = (key, .now) // only once it went through, so a failed send is tried again
        } catch {}
    }

    /// Asks Instinct for a ride to this place. Returns an error to show, or nil.
    func rideTo(label: String, coordinate: CLLocationCoordinate2D, address: String?) async -> String? {
        guard let api else { return "Not paired" }
        busy = true
        defer { busy = false }
        var pickup: (Double, Double, Double)?
        if Prefs.shareRideLocation, let loc = await location.current(timeout: 8) {
            pickup = (loc.coordinate.latitude, loc.coordinate.longitude, loc.horizontalAccuracy)
        }
        do {
            let ride = try await api.rideTo(label: label, lat: coordinate.latitude, lon: coordinate.longitude, address: address,
                                            pickup: pickup.map { (lat: $0.0, lon: $0.1, accuracy: $0.2) })
            rides.removeAll { $0.id == ride.id }
            rides.insert(ride, at: 0)
            Platform.success()
            show("Asked your agent for a ride to \(label)")
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            report(error)
            return error.localizedDescription
        }
    }

    func deleteMapPlace(_ p: MapPlaceItem) async {
        guard let api else { return }
        mapPlaces.removeAll { $0.id == p.id }
        do { try await api.deleteMapPlace(p.id) } catch { report(error); await refresh() }
    }

    // MARK: - Tell me when

    func addAlert(_ text: String) async -> Bool {
        guard let api else { return false }
        do {
            alerts.insert(try await api.createAlert(text), at: 0)
            show("Your agent will tell you")
            return true
        } catch {
            report(error)
            return false
        }
    }

    func cancelAlert(_ a: WatchAlert) async {
        guard let api else { return }
        alerts.removeAll { $0.id == a.id }
        do { _ = try await api.cancelAlert(a.id) } catch { report(error); await refresh() }
    }

    // MARK: - Updates

    func updateAction(_ u: UpdateItem, _ action: String) async {
        guard let api, var t = today, let i = t.updates.firstIndex(where: { $0.id == u.id }) else { return }
        switch action {
        case "read": t.updates[i].read = true
        case "unread": t.updates[i].read = false
        case "dismiss": t.updates[i].dismissed = true; t.updates[i].read = true
        case "restore": t.updates[i].dismissed = false
        default: break
        }
        today = t
        if action == "dismiss" {
            show("Update dismissed") { [weak self] in Task { await self?.updateAction(u, "restore") } }
        }
        do { try await api.update(u.id, action) } catch { report(error) }
    }

    func markAllRead() async {
        guard var t = today else { return }
        for i in t.updates.indices { t.updates[i].read = true }
        today = t
        try? await api?.markAllRead()
    }

    // MARK: - Get me home

    var activeRide: RideItem? {
        // A request Instinct stopped updating hours ago isn't "on it" any more (and mustn't block a new one).
        // It stays in Activity, never marked done.
        rides.first {
            let age = Date.now.timeIntervalSince($0.updatedAt)
            return $0.type == "ride_home" && $0.status != "cancelled" && ($0.open ? age < 3 * 3600 : age < 30 * 60)
        }
    }

    func getMeHome() async {
        guard let api, !busy, !(activeRide?.open ?? false) else { return }
        busy = true
        defer { busy = false }
        var pickup: (Double, Double, Double)?
        if UserDefaults(suiteName: Config.appGroup)?.object(forKey: "shareRideLocation") as? Bool ?? true,
           let loc = await location.current(timeout: 8) {
            pickup = (loc.coordinate.latitude, loc.coordinate.longitude, loc.horizontalAccuracy)
        }
        do {
            let ride = try await api.getMeHome(pickup: pickup.map { (lat: $0.0, lon: $0.1, accuracy: $0.2) })
            rides.removeAll { $0.id == ride.id }
            rides.insert(ride, at: 0)
            Platform.success()
            show("Request sent to your agent")
            _ = try? LiveActivities.startRide(RideAction(id: ride.id, type: ride.type, status: ride.status, open: ride.open, note: ride.note, createdAt: ride.createdAt, updatedAt: ride.updatedAt))
            activityTick += 1
        } catch { report(error) }
    }

    /// Tells Instinct you'll be late. Returns an error to show, or nil.
    func runningLate(note: String) async -> String? {
        guard let api else { return "Not paired" }
        do {
            let a = try await api.runningLate(note: String(note.prefix(140)))
            rides.removeAll { $0.id == a.id }
            rides.insert(a, at: 0)
            Platform.success()
            show("Told your agent you're running late")
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            report(error)
            return error.localizedDescription
        }
    }

    func cancelRide(_ r: RideItem) async {
        guard let api else { return }
        do {
            let updated = try await api.cancelRide(r.id)
            if let i = rides.firstIndex(where: { $0.id == r.id }) { rides[i] = updated }
            await LiveActivities.end(.ride, itemId: r.id)
            show("Request cancelled")
        } catch { report(error) }
    }

    // MARK: - Theme for the watch

    private var themeTask: Task<Void, Never>?

    /// Sends the accent colour for the watch to follow. Waits a moment so dragging the colour picker sends once.
    func pushTheme() {
        guard let api else { return }
        themeTask?.cancel()
        themeTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            try? await api.saveTheme(accent: Theme.accentChoice.rawValue, custom: Theme.customHex)
        }
    }

    // MARK: - Settings

    func saveSettings(_ body: [String: Any]) async -> String? {
        guard let api else { return nil }
        do {
            settings = try await api.saveSettings(body)
            await LocalAlerts.scheduleReminders(todos, leadMinutes: settings?.reminderLeadMinutes ?? 60, force: true)
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            report(error)
            return error.localizedDescription
        }
    }

    func approve(code: String) async -> Result<String, Error> {
        guard let api else { return .failure(WatchAPIError.unauthorized) }
        do {
            let who = try await api.lookupPairing(code)
            return .success(who.deviceName)
        } catch { return .failure(error) }
    }

    func confirmApprove(code: String) async -> String? {
        guard let api else { return nil }
        do {
            let name = try await api.approvePairing(code)
            await loadDevices()
            return "\(name) connected."
        } catch { return error.localizedDescription }
    }

    func removeDevice(_ d: PairedDevice) async {
        do {
            try await api?.removeDevice(d.id)
            show("Removed \(d.name)")
        } catch { report(error) }
        await loadDevices()
    }

    // MARK: - Live Activities

    func startActivity(_ start: () throws -> Bool) {
        do {
            if !LiveActivities.enabled {
                error = "Live Activities are off. Turn them on in Settings → Fyrvakt → Live Activities."
            } else if try start() {
                Platform.success()
                show("Live Activity started — check your Lock Screen")
            }
        } catch {
            self.error = "Couldn't start it: \(error.localizedDescription)"
        }
        activityTick += 1
    }

    /// Ends Instinct's own countdowns (your agent's have their own Remove buttons).
    func endActivities() async {
        await LiveActivities.end()
        activityTick += 1
    }

    // MARK: - Live Activity studio

    func loadLivePresets() async throws -> [LivePresetItem] {
        guard let api else { return [] }
        return try await api.livePresets()
    }

    /// Starts one you built. Returns an error message to show, or nil when it worked.
    func startLiveActivity(_ body: [String: Any]) async -> String? {
        guard let api else { return "Not paired" }
        do {
            let made = try await api.createLiveActivity(body)
            await refresh() // the app is open, so syncing puts it on the Lock Screen right away
            Platform.success()
            show("Started “\(made.title)”")
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            if case WatchAPIError.unauthorized = error { report(error) }
            return error.localizedDescription
        }
    }

    /// Changes a running one (yours or Instinct's). Returns an error message to show, or nil when it worked.
    func editLiveActivity(_ a: AgentLiveActivity, _ body: [String: Any]) async -> String? {
        guard let api else { return "Not paired" }
        do {
            let edited = try await api.updateLiveActivity(a.id, body)
            await refresh() // syncing redraws it on the Lock Screen
            Platform.success()
            show("Updated “\(edited.title)”")
            return nil
        } catch {
            if case WatchAPIError.server(let m) = error { return m }
            if case WatchAPIError.unauthorized = error { report(error) }
            return error.localizedDescription
        }
    }

    func endLiveActivity(_ a: AgentLiveActivity) async {
        guard let api else { return }
        do { try await api.endLiveActivity(a.id) } catch { report(error) }
        await refresh()
    }

    func saveLivePreset(_ body: [String: Any]) async -> String? {
        guard let api else { return "Not paired" }
        do { try await api.saveLivePreset(body); return nil } catch {
            if case WatchAPIError.server(let m) = error { return m }
            return error.localizedDescription
        }
    }

    func deleteLivePreset(_ p: LivePresetItem) async {
        guard let api else { return }
        do { try await api.deleteLivePreset(p.name) } catch { report(error) }
    }

    // MARK: - Live Activities from your agent

    private static func activeAgentActivities(_ g: Glance?, now: Date = .now) -> [AgentLiveActivity] {
        (g?.liveActivities ?? []).filter { $0.isActive && ($0.endAt.map { $0 > now } ?? true) }
    }

    /// Starts (the app is open, so iOS allows it), updates and ends them on this phone, then tells
    /// the bridge what went up and what you swiped away. `canStart` is checked right before each start.
    private func syncAgentActivities(_ g: Glance, _ api: AppAPI, canStart: @autoclosure () -> Bool) async {
        let result = await LiveActivities.syncAgent(g.liveActivities, canStart: canStart())
        if !result.started.isEmpty || !result.userDismissed.isEmpty {
            LocalAlerts.clearLiveActivityNotices(result.started)
            Task { await api.report(result) }
        }
        let gone = removedAgentActivities.union(result.userDismissed)
        agentActivities = Self.activeAgentActivities(g).filter { !gone.contains($0.id) }
    }

    /// Removes one: from Today, from the Lock Screen and on the bridge (it won't come back).
    func dismissAgentActivity(_ a: AgentLiveActivity) async {
        removedAgentActivities.insert(a.id)
        agentActivities.removeAll { $0.id == a.id }
        await LiveActivities.dismissAgent(a.id)
        activityTick += 1
        show("Removed “\(a.title)”")
        do { try await api?.dismissLiveActivity(a.id) } catch {
            // Offline or the bridge said no: the next sync tells it again.
            if case WatchAPIError.unauthorized = error { report(error) }
        }
    }

    /// The shared glance (for Live Activity buttons built from fresh data).
    var glance: Glance? { GlanceCache.load() }
}

/// Editable copy for the to-do sheet.
struct TodoDraft: Identifiable {
    let id = UUID()
    var todoId: String?
    var title = ""
    var notes = ""
    var hasDeadline = false
    var due = TodoDraft.defaultDue()
    var priority: PriorityLevel = .normal
    var fromAgent = false
    var dueOriginal: Date?
    var snoozedUntil: Date?

    init(_ t: TodoItem? = nil) {
        guard let t else { return }
        todoId = t.id
        title = t.title
        notes = t.notes ?? ""
        hasDeadline = t.dueAt != nil
        due = t.dueAt ?? Self.defaultDue()
        dueOriginal = t.dueAt
        priority = t.level
        fromAgent = t.fromAgent
        snoozedUntil = t.snoozedUntil
    }

    static func defaultDue(_ now: Date = .now) -> Date {
        let cal = Calendar.current
        return cal.component(.hour, from: now) < 16
            ? cal.date(bySettingHour: 17, minute: 0, second: 0, of: now)!
            : cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: now)!)!
    }
}

extension TodoDraft {
    /// A new to-do due on a given day (from the Week screen's +).
    init(dueOn day: Date) {
        self.init()
        hasDeadline = true
        let cal = Calendar.current
        let fivePM = cal.date(bySettingHour: 17, minute: 0, second: 0, of: day)!
        due = fivePM > .now ? fivePM : TodoDraft.defaultDue()
    }
}

struct CaptureRequest: Equatable {
    let asNote: Bool
    let id = UUID()
}

/// Something done while offline, kept on the device until it can be sent.
struct PendingAction: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case todo, note, done }
    var id = UUID()
    var kind: Kind
    var text: String?
    var due: Date?
    var priority: String?
    var todoId: String?
    var done: Bool?
    var created = Date.now

    /// How a not-yet-sent to-do shows in the list.
    var placeholder: TodoItem? {
        guard kind == .todo else { return nil }
        return TodoItem(localId: "local-\(id.uuidString)", title: text ?? "", dueAt: due, priority: PriorityLevel(priority ?? "normal"), createdAt: created)
    }
}

enum Outbox {
    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Config.appGroup)?.appending(path: "outbox.json")
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "\(Config.appGroup)/outbox.json")
    }

    static func load() -> [PendingAction] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PendingAction].self, from: data)) ?? []
    }

    static func save(_ items: [PendingAction]) {
        guard let url else { return }
        if items.isEmpty { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Last good data saved on the phone, so the app opens instantly (and offline).
enum Snapshot {
    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Config.appGroup)?.appending(path: "snapshot.json")
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "\(Config.appGroup)/snapshot.json")
    }

    private struct Raw: Codable { let today: Data; let todos: Data }

    static func save(today: TodayData, todos: [TodoItem]) {
        // Re-fetching raw JSON isn't possible here, so encode through a lightweight mirror.
        guard let url, let t = try? JSONEncoder().encode(TodayMirror(today)), let l = try? JSONEncoder().encode(todos.map(TodoMirror.init)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Raw(today: t, todos: l)).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func load() -> (today: TodayData, todos: [TodoItem])? {
        guard let url, let data = try? Data(contentsOf: url), let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        let dec = WatchAPI.decoder
        guard let t = try? dec.decode(TodayData.self, from: raw.today), let l = try? dec.decode(Lossy<TodoItem>.self, from: raw.todos) else { return nil }
        return (t, l.items)
    }

    static func clear() { if let url { try? FileManager.default.removeItem(at: url) } }
}

/// Snake-case mirrors so the snapshot decodes with the same decoder as the bridge's JSON.
private struct TodayMirror: Encodable {
    let date: String, headline: String?, summary: String?, schedule: [EventMirror], updates: [UpdateMirror]
    init(_ t: TodayData) {
        date = t.date; headline = t.headline; summary = t.summary
        schedule = t.schedule.map(EventMirror.init); updates = t.updates.map(UpdateMirror.init)
    }
}

private struct EventMirror: Encodable {
    let title: String, start: String?, end: String?, all_day: Bool, location: String?, notes: String?, leave_by: String?, category: String?, lat: Double?, lon: Double?
    init(_ e: EventItem) {
        title = e.title; start = e.start?.ISO8601Format(); end = e.end?.ISO8601Format(); all_day = e.allDay; location = e.location
        notes = e.notes; leave_by = e.leaveBy?.ISO8601Format(); category = e.category; lat = e.lat; lon = e.lon
    }
}

private struct UpdateMirror: Encodable {
    let id: String, kind: String, title: String, body: String?, priority: String, url: String?, created_at: String, expires_at: String?, read: Bool, dismissed: Bool
    init(_ u: UpdateItem) {
        id = u.id; kind = u.kind; title = u.title; body = u.body; priority = u.priority; url = u.url?.absoluteString
        created_at = u.createdAt.ISO8601Format(); expires_at = u.expiresAt?.ISO8601Format(); read = u.read; dismissed = u.dismissed
    }
}

private struct TodoMirror: Encodable {
    let id: String, title: String, notes: String?, due_at: String?, priority: String, source: String, done: Bool, completed_at: String?, created_at: String?, snoozed_until: String?
    init(_ t: TodoItem) {
        id = t.id; title = t.title; notes = t.notes; due_at = t.dueAt?.ISO8601Format(); priority = t.priority; source = t.source
        done = t.done; completed_at = t.completedAt?.ISO8601Format(); created_at = t.createdAt?.ISO8601Format(); snoozed_until = t.snoozedUntil?.ISO8601Format()
    }
}

// MARK: - Location (only when you use the Map tab or Get me home)

@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var last: CLLocation?
    private(set) var status: CLAuthorizationStatus
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    var denied: Bool { status == .denied || status == .restricted }

    nonisolated private static func whenInUse(_ s: CLAuthorizationStatus) -> Bool {
        #if os(iOS)
        s == .authorizedWhenInUse
        #else
        false
        #endif
    }

    func current(timeout: TimeInterval = 10) async -> CLLocation? {
        if let last, Date.now.timeIntervalSince(last.timestamp) < 60 { return last }
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        if denied { return nil }
        manager.requestLocation()
        return await withCheckedContinuation { cont in
            waiters.append(cont)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                // A timeout only falls back to a fix from the last 5 minutes: a stale position must not become a pickup point.
                self.resolve(self.last.flatMap { Date.now.timeIntervalSince($0.timestamp) < 300 ? $0 : nil })
            }
        }
    }

    private func resolve(_ loc: CLLocation?) {
        let w = waiters
        waiters = []
        w.forEach { $0.resume(returning: loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in
            self.last = loc
            self.resolve(loc)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.resolve(self.last) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            self.status = s
            if s == .authorizedAlways || Self.whenInUse(s) { manager.requestLocation() }
            if s == .denied || s == .restricted { self.resolve(nil) }
        }
    }
}
