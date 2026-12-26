import Foundation

/// Live Activities are an iPhone feature. The shared code calls these; on the Mac they do nothing.
enum LiveActivities {
    enum Kind { case leave, deadline, ride, custom }
    static var enabled: Bool { false }
    static func end(_ kind: Kind? = nil, itemId: String? = nil) async {}
    static func sync(with g: Glance?, now: Date = .now) async {}
    static func autoStartLeave(_ g: Glance?, now: Date = .now) {}
    static func startLeave(_ ev: ScheduleItem) throws -> Bool { false }
    static func startDeadline(_ t: Todo) throws -> Bool { false }
    static func startRide(_ r: RideAction) throws -> Bool { false }
    // Your agent's Live Activities still show on Today and in the menu bar; there's just no Lock Screen.
    // Ones you remove are kept here (like the iPhone does) so a Remove that didn't reach the bridge is sent again.
    private static let dismissedKey = "macAgentDismissed"
    private static var defaults: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }
    private static var dismissedIds: Set<String> { Set(defaults.stringArray(forKey: dismissedKey) ?? []) }

    static func syncAgent(_ items: [AgentLiveActivity]?, canStart: Bool, now: Date = .now) async -> AgentActivitySyncResult {
        var result = AgentActivitySyncResult()
        guard let items else { return result } // fetch failed: change nothing
        let listed = Set(items.map(\.id))
        let kept = dismissedIds.intersection(listed) // forget ids the bridge no longer lists
        defaults.set(Array(kept), forKey: dismissedKey)
        // Still active on the bridge means the earlier dismiss didn't get through: say it again (idempotent).
        result.userDismissed = items.filter { $0.isActive && kept.contains($0.id) }.map(\.id)
        return result
    }
    static func dismissAgent(_ id: String) async {
        var s = dismissedIds
        s.insert(id)
        defaults.set(Array(s), forKey: dismissedKey)
    }
    static func endAllAgent() async {}
}
