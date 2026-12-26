import AppIntents
import Foundation

/// Where a Control Center / Action Button control should take you inside the app.
enum InstinctRoute: String, AppEnum {
    case ride, todo, note, deadlines

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent action"
    static let caseDisplayRepresentations: [InstinctRoute: DisplayRepresentation] = [
        .ride: "Get me home", .todo: "New to-do", .note: "Note to your agent", .deadlines: "Deadlines",
    ]

    /// The matching Home Screen quick action, which the app already knows how to run.
    var quickAction: String { self == .ride ? "home" : rawValue }
}

/// Opens Instinct at a route. It only leaves a note for the app: the app runs the route with its
/// usual confirmations (Get me home always asks first), so a stray tap in Control Center can't send anything.
struct OpenInstinctRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Fyrvakt"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @Parameter(title: "Action") var route: InstinctRoute

    init() {}
    init(route: InstinctRoute) { self.route = route }

    func perform() async throws -> some IntentResult {
        UserDefaults(suiteName: Config.appGroup)?.set(route.quickAction, forKey: "pendingRoute")
        return .result()
    }
}
