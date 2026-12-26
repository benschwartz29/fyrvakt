import AppIntents
import Foundation

// Your to-dos as things Siri, Shortcuts and Spotlight can name: "Mark problem set 4 done in Fyrvakt".

struct TodoEntity: AppEntity {
    let id: String
    let title: String
    let dueAt: Date?

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "To-Do"
    static let defaultQuery = TodoQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(dueAt.map { Fmt.dueText($0) } ?? "No deadline")")
    }

    init(_ t: TodoItem) {
        id = t.id
        title = t.title
        dueAt = t.dueAt
    }
}

struct TodoQuery: EntityStringQuery {
    /// The live list when the app is running, otherwise the copy saved on disk.
    @MainActor private func open() -> [TodoItem] {
        let all = AppStore.current?.todos ?? Snapshot.load()?.todos ?? []
        return all.filter { !$0.done }
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [TodoEntity] {
        let all = AppStore.current?.todos ?? Snapshot.load()?.todos ?? []
        return all.filter { identifiers.contains($0.id) }.map(TodoEntity.init)
    }

    @MainActor func suggestedEntities() async throws -> [TodoEntity] {
        open().filter { !$0.isSnoozed() }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
            .prefix(10).map(TodoEntity.init)
    }

    @MainActor func entities(matching string: String) async throws -> [TodoEntity] {
        open().filter { $0.title.localizedCaseInsensitiveContains(string) }.map(TodoEntity.init)
    }
}

struct MarkTodoDoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark To-Do Done"
    static let description = IntentDescription("Checks off one of your Fyrvakt to-dos.")

    @Parameter(title: "To-do") var todo: TodoEntity

    static var parameterSummary: some ParameterSummary { Summary("Mark \(\.$todo) done") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            _ = try await IntentSupport.requireAPI().updateTodo(todo.id, done: true)
            await IntentSupport.afterChange()
            return .result(dialog: "Done: \(todo.title).")
        } catch { throw IntentFailure.from(error) }
    }
}

struct SnoozeTodoEntityIntent: AppIntent {
    static let title: LocalizedStringResource = "Snooze a To-Do"
    static let description = IntentDescription("Hides a to-do until later (tomorrow at 8 AM unless you pick a time).")

    @Parameter(title: "To-do") var todo: TodoEntity
    @Parameter(title: "Until") var until: Date?

    static var parameterSummary: some ParameterSummary { Summary("Snooze \(\.$todo) until \(\.$until)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        let when = until ?? Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)!
        do {
            _ = try await IntentSupport.requireAPI().updateTodo(todo.id, snoozedUntil: .some(when))
            await IntentSupport.afterChange()
            return .result(dialog: "Snoozed until \(Fmt.dueText(when)).")
        } catch { throw IntentFailure.from(error) }
    }
}

struct ShowTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Show a To-Do"
    static let openAppWhenRun = true

    @Parameter(title: "To-do") var todo: TodoEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let store = AppStore.current else { return .result() }
        store.tab = .deadlines
        if let t = store.todos.first(where: { $0.id == todo.id }) { store.editing = TodoDraft(t) }
        return .result()
    }
}
