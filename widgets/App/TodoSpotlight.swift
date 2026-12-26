import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Open to-dos in system search: swipe down on the Home Screen, type "problem set", tap to open it.
/// Titles are private, so this can be turned off in Settings (and is cleared when you unpair).
enum TodoSpotlight {
    static let domain = "todos"

    static var enabled: Bool {
        get { Prefs.defaults.object(forKey: "spotlightTodos") as? Bool ?? true }
        set { Prefs.defaults.set(newValue, forKey: "spotlightTodos") }
    }

    private static var lastIndexed: Set<String> = []

    static func reindex(_ todos: [TodoItem]) async {
        guard enabled else { return }
        let now = Date.now
        let open = todos.filter { !$0.done && !$0.isSnoozed(now) }
        // Skip the work when nothing searchable changed (this runs after every refresh).
        let key = Set(open.map { "\($0.id)|\($0.title)|\($0.dueAt?.timeIntervalSince1970 ?? 0)" })
        guard key != lastIndexed else { return }
        lastIndexed = key
        let items = open.map { t in
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = t.title
            attrs.contentDescription = [t.dueAt.map { "Due \(Fmt.dueText($0))" }, t.notes].compactMap { $0 }.joined(separator: " · ")
            attrs.keywords = ["to-do", "deadline", "Fyrvakt"]
            attrs.dueDate = t.dueAt
            return CSSearchableItem(uniqueIdentifier: "todo:\(t.id)", domainIdentifier: domain, attributeSet: attrs)
        }
        let index = CSSearchableIndex.default()
        try? await index.deleteSearchableItems(withDomainIdentifiers: [domain])
        try? await index.indexSearchableItems(items)
    }

    static func clear() async {
        lastIndexed = []
        try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain])
    }

    /// The to-do a tapped search result points at.
    static func todoId(from activity: NSUserActivity) -> String? {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, id.hasPrefix("todo:") else { return nil }
        return String(id.dropFirst(5))
    }
}
