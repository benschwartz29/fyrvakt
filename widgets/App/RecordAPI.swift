import Foundation

/// Bridge v5: projects, captures, assignments, schedule items, preferences and delivery.
extension AppAPI {
    private struct ProjectsBody: Decodable { let projects: Lossy<ProjectItem> }
    private struct ProjectBody: Decodable { let project: ProjectItem }
    private struct CapturesBody: Decodable { let captures: Lossy<CaptureItem> }
    private struct AssignmentBody: Decodable { let assignment: AssignmentItem }
    private struct PreferenceBody: Decodable { let preference: PreferenceItem }
    private struct PermissionsBody: Decodable { let permissions: [String: String] }
    struct ItemBody: Decodable { let date: String; let item: EventItem? }

    func projects() async throws -> [ProjectItem] { (try await send("GET", "/v1/projects") as ProjectsBody).projects.items }
    func project(_ id: String) async throws -> ProjectItem { (try await send("GET", "/v1/projects/\(id)") as ProjectBody).project }
    func cancelProject(_ id: String) async throws -> ProjectItem { (try await send("POST", "/v1/projects/\(id)/cancel") as ProjectBody).project }

    func captures() async throws -> [CaptureItem] { (try await send("GET", "/v1/captures") as CapturesBody).captures.items }
    func deleteCapture(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/captures/\(id)") }

    /// The raw file, for previewing a capture.
    func captureFile(_ id: String, idx: Int) async throws -> Data {
        var req = URLRequest(url: creds.serverURL.appending(path: "/v1/captures/\(id)/files/\(idx)"))
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        let (data, res) = try await Self.session.data(for: req) // no redirects: the key only goes to your bridge
        guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw WatchAPIError.server("That file isn't available any more.") }
        return data
    }

    func assignment(todoId: String) async throws -> AssignmentItem? {
        do { return (try await send("GET", "/v1/assignments/\(todoId)") as AssignmentBody).assignment } catch WatchAPIError.server { return nil }
    }
    func setCompletion(todoId: String, _ c: Completion) async throws -> AssignmentItem {
        (try await send("POST", "/v1/assignments/\(todoId)/completion", body: ["completion": c.rawValue]) as AssignmentBody).assignment
    }

    func editScheduleItem(_ id: String, revision: Int, _ fields: [String: Any]) async throws -> ItemBody {
        var body = fields
        body["if_revision"] = revision
        return try await send("PATCH", "/v1/schedule/items/\(id)", body: body)
    }
    func resolveConflict(_ id: String, keepMine: Bool) async throws -> ItemBody {
        try await send("POST", "/v1/schedule/items/\(id)/resolve", body: ["keep": keepMine ? "mine" : "agent"])
    }

    func preferences() async throws -> PreferencesData { try await send("GET", "/v1/preferences") }
    func savePreference(category: String, label: String, value: String) async throws -> PreferenceItem {
        (try await send("POST", "/v1/preferences", body: ["category": category, "label": label, "value": value]) as PreferenceBody).preference
    }
    func confirmPreference(_ id: String, value: String? = nil) async throws -> PreferenceItem {
        (try await send("PATCH", "/v1/preferences/\(id)", body: value.map { ["value": $0] } ?? [:]) as PreferenceBody).preference
    }
    func deletePreference(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/preferences/\(id)") }
    func savePermissions(_ p: [String: String]) async throws -> [String: String] {
        (try await send("PUT", "/v1/permissions", body: p) as PermissionsBody).permissions
    }

    func delivery() async throws -> DeliveryData { try await send("GET", "/v1/delivery") }
}
