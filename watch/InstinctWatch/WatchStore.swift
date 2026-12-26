import Foundation
import Observation
import SwiftUI
import WatchKit
import WidgetKit

@MainActor
@Observable
final class WatchStore {
    private(set) var creds = CredentialStore.load()
    private(set) var glance = GlanceCache.load()
    private(set) var lastSync: Date?
    private(set) var pairCode: String?
    private(set) var pairExpires: Date?
    var error: String?
    var busy = false
    /// Debug only: launch with `-demo` to show sample data without a bridge (for checking the design).
    private(set) var isDemo = false
    /// Bumped when the accent colour changes, so views that read `accent` redraw.
    private(set) var themeTick = 0
    var accent: Color { _ = themeTick; return Theme.accent }
    /// To-dos just checked off here, shown with an Undo for a few seconds.
    private(set) var recentlyDone: [String: Todo] = [:]

    private var pairTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var undoTimers: [String: Task<Void, Never>] = [:]
    /// Bumped on unpair, so a request that started before can't write old data back afterwards.
    private var generation = 0

    var isPaired: Bool { creds != nil }
    /// No network in demo mode (its key is fake: a refusal would sign the watch out).
    private var api: WatchAPI? { isDemo ? nil : creds.map(WatchAPI.init) }

    // MARK: Pairing (code shown here, approved on the iPhone)

    /// Safe to call repeatedly (e.g. on every wrist raise): an existing code keeps working until it expires.
    func startPairing() {
        guard pairTask == nil, !isPaired else { return }
        pairTask = Task { [weak self] in
            defer { self?.pairTask = nil }
            while !Task.isCancelled, let self, !self.isPaired {
                do {
                    let start = try await WatchAPI(base: Config.server).startPairing(deviceName: WKInterfaceDevice.current().name)
                    self.pairCode = start.code
                    self.pairExpires = start.expiresAt
                    self.error = nil
                    if try await self.waitForApproval(start) { return }
                } catch {
                    self.error = error.localizedDescription
                }
                // Always pause before asking for a new code (no tight loop if clocks disagree).
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Polls until approved (true) or the code expires (false). Network hiccups keep the same code.
    private func waitForApproval(_ start: WatchAPI.PairStart) async throws -> Bool {
        let client = WatchAPI(base: Config.server)
        // Use the watch's own clock for the 10-minute window, in case it disagrees with the server.
        let deadline = Date.now.addingTimeInterval(min(max(start.expiresAt.timeIntervalSinceNow, 60), 600))
        while !Task.isCancelled, Date.now < deadline {
            try await Task.sleep(for: .seconds(max(2, start.intervalSeconds)))
            do {
                let r = try await client.poll(secret: start.pollSecret)
                if r.status == "approved", let token = r.token, let id = r.deviceId {
                    let c = Credentials(serverURL: Config.server, token: token, deviceId: id)
                    try CredentialStore.save(c)
                    creds = c
                    pairCode = nil
                    error = nil
                    WKInterfaceDevice.current().play(.success)
                    await refresh()
                    return true
                }
                error = nil
            } catch WatchAPIError.expired {
                return false
            } catch {
                self.error = "Waiting for connection… (\(error.localizedDescription))"
            }
        }
        return false
    }

    func stopPairing() { pairTask?.cancel() }

    /// Follows the accent colour picked on the iPhone.
    private func applyTheme(_ t: ThemeChoice?) {
        guard let t, let choice = ThemeAccent(rawValue: t.accent) else { return }
        let hex = t.custom ?? Theme.customHex
        guard choice != Theme.accentChoice || hex != Theme.customHex else { return }
        Theme.accentChoice = choice
        Theme.customHex = hex
        themeTick += 1
        WidgetCenter.shared.reloadAllTimelines()
    }

    #if DEBUG
    func loadDemo() {
        isDemo = true
        creds = Credentials(serverURL: Config.defaultServer, token: "demo", deviceId: "demo")
        let now = Date.now
        func todo(_ id: String, _ title: String, _ due: TimeInterval?, _ priority: String = "normal") -> Todo {
            Todo(id: id, title: title, notes: nil, dueAt: due.map { now.addingTimeInterval($0) }, priority: priority, source: "agent", done: false, snoozedUntil: nil)
        }
        let list = [
            todo("1", "Econ problem set 4", -3600 * 5, "high"),
            todo("2", "Reply to Prof. Klavan", 3600 * 2),
            todo("3", "Pay phone bill", 3600 * 6),
            todo("4", "Buy gift for Mom", 86400 * 3),
            todo("5", "Book dentist", nil),
        ]
        glance = Glance(
            now: now, nextDue: list[0], overdueCount: 1, dueTodayCount: 3, openCount: list.count, todos: list,
            nextEvent: ScheduleItem(title: "Midterm review", start: now.addingTimeInterval(3600 * 2), end: nil, allDay: false,
                                    location: "Library", leaveBy: now.addingTimeInterval(3600 + 1500), category: "class"),
            ride: nil,
            agentStatus: AgentStatus(state: "working", label: "Checking Populi", detail: nil, updatedAt: now),
            unreadCount: 2, latestUrgent: nil
        )
        glance?.waitingCount = 2
        // `-accent blue` previews a colour sent from the phone.
        if let i = CommandLine.arguments.firstIndex(of: "-accent"), i + 1 < CommandLine.arguments.count {
            applyTheme(ThemeChoice(accent: CommandLine.arguments[i + 1], custom: nil))
        }
        glance?.projectsNeedingYou = 1
        asks = [WAsk(id: "a1", kind: "question", title: "Which weekend works for Denver?", body: nil, options: ["Nov 7", "Nov 14"], draft: nil, state: "pending")]
        lastSync = now
    }
    #endif

    // MARK: Live data

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() async {
        guard let api else { return }
        let gen = generation
        do {
            let g = try await api.glance()
            guard gen == generation else { return } // unpaired meanwhile
            applyTheme(g.theme)
            glance = g
            lastSync = .now
            error = nil
            GlanceCache.save(g)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            guard gen == generation else { return }
            handle(error)
        }
    }

    func markDone(_ todo: Todo) async {
        guard let api else { return }
        recentlyDone[todo.id] = todo
        removeLocally(todo.id)
        WKInterfaceDevice.current().play(.success)
        do {
            _ = try await api.setDone(todo.id, true)
            await refresh()
            // One timer per item, so a later "done" isn't cleared early by an older timer.
            undoTimers[todo.id]?.cancel()
            undoTimers[todo.id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.recentlyDone[todo.id] = nil
                self?.undoTimers[todo.id] = nil
            }
        } catch {
            recentlyDone[todo.id] = nil
            handle(error)
            await refresh()
        }
    }

    func undo(_ todo: Todo) async {
        guard let api else { return }
        recentlyDone[todo.id] = nil
        undoTimers[todo.id]?.cancel()
        undoTimers[todo.id] = nil
        WKInterfaceDevice.current().play(.click)
        do {
            _ = try await api.setDone(todo.id, false)
        } catch {
            handle(error)
        }
        await refresh()
    }

    func getMeHome() async {
        guard let api, !(glance?.ride?.open ?? false) else { return } // already on its way
        busy = true
        defer { busy = false }
        do {
            glance?.ride = try await api.getMeHome()
            WKInterfaceDevice.current().play(.success)
            await refresh()
        } catch {
            WKInterfaceDevice.current().play(.failure)
            handle(error)
        }
    }

    func cancelRide() async {
        guard let api, let ride = glance?.ride else { return }
        do {
            glance?.ride = try await api.cancel(ride.id)
            await refresh()
        } catch {
            handle(error)
        }
    }

    // MARK: Questions, capture, updates, projects, trains

    private(set) var asks: [WAsk] = []
    private(set) var updates: [WUpdate] = []
    private(set) var projects: [WProject] = []
    private(set) var stations: [WStation] = []
    private(set) var departures: [WDeparture] = []
    /// The station picked on the Trains screen, remembered between launches.
    var stationSlug = UserDefaults.standard.string(forKey: "railStation") ?? "downtown" {
        didSet { UserDefaults.standard.set(stationSlug, forKey: "railStation") }
    }

    var pendingAsks: [WAsk] { asks.filter(\.isPending) }

    func loadAsks() async {
        guard let api else { return }
        do { asks = try await api.asks() } catch { handle(error) }
    }

    /// Answers with one of the ask's buttons. True if it went through.
    @discardableResult
    func answer(_ ask: WAsk, choice: String?, text: String? = nil) async -> Bool {
        guard let api else { return false }
        do {
            let updated = try await api.answer(ask.id, choice: choice, text: text)
            if let i = asks.firstIndex(where: { $0.id == ask.id }) { asks[i] = updated }
            WKInterfaceDevice.current().play(.success)
            await refresh()
            return true
        } catch {
            WKInterfaceDevice.current().play(.failure)
            handle(error)
            return false
        }
    }

    func later(_ ask: WAsk) async {
        guard let api else { return }
        do {
            try await api.later(ask.id)
            WKInterfaceDevice.current().play(.click)
            await loadAsks()
            await refresh()
        } catch { handle(error) }
    }

    /// A to-do or a note to Instinct, dictated or scribbled. The same id is reused if it has to be retried.
    @discardableResult
    func capture(_ text: String, asNote: Bool) async -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, !clean.isEmpty else { return false }
        let requestId = "watch-\(UUID().uuidString)"
        for attempt in 0..<2 {
            do {
                try await api.capture(clean, asNote: asNote, requestId: requestId)
                WKInterfaceDevice.current().play(.success)
                await refresh()
                return true
            } catch WatchAPIError.network where attempt == 0 {
                try? await Task.sleep(for: .seconds(2)) // same id: if the first one arrived, this won't add a copy
            } catch {
                break
            }
        }
        WKInterfaceDevice.current().play(.failure)
        error = "Couldn't send. Check the connection and try again."
        return false
    }

    func loadUpdates() async {
        guard let api else { return }
        do { updates = try await api.updates() } catch { handle(error) }
    }

    func markRead(_ u: WUpdate) async {
        guard let api, u.read != true else { return }
        if let i = updates.firstIndex(where: { $0.id == u.id }) { updates[i].read = true }
        try? await api.markRead(u.id)
        await refresh()
    }

    func loadProjects() async {
        guard let api else { return }
        do { projects = try await api.projects() } catch { handle(error) }
    }

    func loadTrains() async {
        guard let api else { return }
        do {
            if stations.isEmpty { stations = try await api.stations() }
            departures = try await api.departures(stationSlug)
        } catch { handle(error) }
    }

    func unpair() async {
        var serverError: String?
        do { try await api?.unpair() } catch {
            serverError = "Removed from this watch, but the server couldn't be reached. Remove it from your phone's Settings → Paired devices to be sure."
        }
        signOut()
        error = serverError
    }

    private func signOut() {
        generation += 1
        stopPolling()
        undoTimers.values.forEach { $0.cancel() }
        undoTimers = [:]
        recentlyDone = [:]
        lastSync = nil
        error = nil
        busy = false
        CredentialStore.delete()
        GlanceCache.clear()
        WidgetCenter.shared.reloadAllTimelines()
        creds = nil
        glance = nil
        startPairing()
    }

    private func removeLocally(_ id: String) {
        guard var g = glance else { return }
        g.todos.removeAll { $0.id == id }
        if g.nextDue?.id == id { g.nextDue = g.todos.first { $0.dueAt != nil } }
        glance = g
    }

    private func handle(_ error: Error) {
        if case WatchAPIError.unauthorized = error {
            signOut()
            self.error = "This watch was unpaired. Pair it again."
        } else {
            self.error = error.localizedDescription
        }
    }
}
