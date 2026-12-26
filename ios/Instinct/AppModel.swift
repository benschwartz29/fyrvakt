import Foundation
import Observation
import UIKit

enum AppTab: Hashable { case today, todos, settings }

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var credentials: Credentials?
    private(set) var today: TodayResponse?
    private(set) var todos: [Todo] = []
    private(set) var lastSynced: Date?
    private(set) var isRefreshing = false
    private(set) var pushEnabledOnServer = false
    private(set) var pushRegistered = UserDefaults.standard.bool(forKey: "pushRegistered")
    var errorMessage: String?
    var selectedTab: AppTab = .today

    private var pollTask: Task<Void, Never>?

    private init() {
        credentials = Keychain.load()
    }

    var isPaired: Bool { credentials != nil }
    private var api: APIClient? { credentials.map(APIClient.init(credentials:)) }

    // MARK: Pairing

    func pair(server: String, code: String) async throws {
        let url = try APIClient.validateServerURL(server)
        let response = try await APIClient(baseURL: url, token: nil).pair(code: code, deviceName: UIDevice.current.name)
        let creds = Credentials(serverURL: url, token: response.token, deviceId: response.deviceId)
        try Keychain.save(creds)
        UserDefaults.standard.set(url.absoluteString, forKey: "lastServer")
        Notifications.reset()
        credentials = creds
        errorMessage = nil
        await refresh()
        await Notifications.requestPermission()
        // Succeeds only with a paid Apple developer account (Push Notifications capability).
        UIApplication.shared.registerForRemoteNotifications()
    }

    func unpair() async {
        try? await api?.unpair()
        signOutLocally(reason: nil)
    }

    private func signOutLocally(reason: String?) {
        stopPolling()
        Keychain.delete()
        credentials = nil
        today = nil
        todos = []
        lastSynced = nil
        pushRegistered = false
        UserDefaults.standard.set(false, forKey: "pushRegistered")
        Notifications.reset()
        errorMessage = reason
    }

    // MARK: Live sync

    /// Polls every 20 seconds while the app is on screen.
    func startPolling() {
        guard isPaired, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            await self?.loadDeviceInfo()
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh(fromBackground: Bool = false) async {
        guard let api, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            async let todayRequest = api.today(date: Self.localDate())
            async let todosRequest = api.todos()
            let (newToday, newTodos) = try await (todayRequest, todosRequest)
            today = newToday
            todos = newTodos
            lastSynced = .now
            errorMessage = nil
            await Notifications.scheduleDeadlineReminders(for: newTodos)
            // If Apple push is working the server already alerted us; otherwise alert locally.
            Notifications.announceNewUpdates(newToday.updates, postAlerts: !(pushRegistered && pushEnabledOnServer))
        } catch APIError.unauthorized {
            signOutLocally(reason: "This iPhone was unpaired. Pair it again to keep getting updates.")
        } catch {
            if !fromBackground { errorMessage = error.localizedDescription }
        }
    }

    private func loadDeviceInfo() async {
        guard let api, let info = try? await api.device() else { return }
        pushEnabledOnServer = info.pushEnabledOnServer
    }

    func registerPushToken(_ hex: String) async {
        guard let api, let res = try? await api.setPushToken(hex) else { return }
        pushRegistered = true
        pushEnabledOnServer = res.pushEnabledOnServer
        UserDefaults.standard.set(true, forKey: "pushRegistered")
    }

    // MARK: To-dos

    func toggle(_ todo: Todo) async {
        guard let api, let i = todos.firstIndex(where: { $0.id == todo.id }) else { return }
        let done = !todo.done
        todos[i].done = done // optimistic
        todos[i].completedAt = done ? .now : nil
        do {
            replace(try await api.updateTodo(id: todo.id, ["done": done]))
        } catch {
            report(error)
            await refresh()
        }
        await Notifications.scheduleDeadlineReminders(for: todos)
    }

    func save(_ draft: TodoDraft) async throws {
        guard let api else { return }
        if let id = draft.todoId {
            replace(try await api.updateTodo(id: id, draft.fields))
        } else {
            todos.append(try await api.createTodo(draft.fields))
        }
        await Notifications.scheduleDeadlineReminders(for: todos)
        await refresh()
    }

    func quickAdd(_ title: String) async {
        var draft = TodoDraft()
        draft.title = title
        do { try await save(draft) } catch { report(error) }
    }

    func delete(_ todo: Todo) async {
        guard let api else { return }
        todos.removeAll { $0.id == todo.id }
        do {
            try await api.deleteTodo(id: todo.id)
        } catch {
            report(error)
            await refresh()
        }
        await Notifications.scheduleDeadlineReminders(for: todos)
    }

    private func replace(_ todo: Todo) {
        if let i = todos.firstIndex(where: { $0.id == todo.id }) { todos[i] = todo }
    }

    // MARK: Updates

    func markRead(_ update: LiveUpdate) async {
        guard !update.read, let api, let i = today?.updates.firstIndex(where: { $0.id == update.id }) else { return }
        today?.updates[i].read = true
        _ = try? await api.markRead(updateId: update.id)
    }

    private func report(_ error: Error) {
        if case APIError.unauthorized = error {
            signOutLocally(reason: "This iPhone was unpaired. Pair it again to keep getting updates.")
        } else {
            errorMessage = error.localizedDescription
        }
    }

    static func localDate(_ date: Date = .now) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }
}
