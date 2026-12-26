import Foundation
import SwiftUI

enum Priority: String, Codable, CaseIterable, Identifiable {
    case low, normal, high, urgent

    var id: Self { self }

    var label: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .low: .secondary
        case .normal: .accentColor
        case .high: .orange
        case .urgent: .red
        }
    }
}

struct Todo: Codable, Identifiable, Hashable {
    let id: String
    var externalId: String?
    var title: String
    var notes: String?
    var dueAt: Date?
    var priority: Priority
    var source: String
    var done: Bool
    var completedAt: Date?
    var createdAt: Date
    var updatedAt: Date

    var fromAgent: Bool { source == "agent" }
    var isOverdue: Bool { !done && (dueAt.map { $0 < .now } ?? false) }
}

struct LiveUpdate: Codable, Identifiable, Hashable {
    let id: String
    var kind: String
    var title: String
    var body: String?
    var priority: Priority
    var url: URL?
    var createdAt: Date
    var expiresAt: Date?
    var read: Bool

    var symbol: String {
        switch kind {
        case "briefing": "sun.max.fill"
        case "reminder": "bell.fill"
        case "alert": "exclamationmark.triangle.fill"
        case "schedule": "calendar"
        case "travel": "car.fill"
        case "weather": "cloud.sun.fill"
        case "email": "envelope.fill"
        case "message": "message.fill"
        case "news": "newspaper.fill"
        case "finance": "dollarsign.circle.fill"
        case "health": "heart.fill"
        default: "sparkles"
        }
    }
}

struct ScheduleItem: Codable, Hashable, Identifiable {
    var title: String
    var start: Date?
    var end: Date?
    var allDay: Bool
    var location: String?
    var notes: String?

    var id: String { "\(title)|\(start?.timeIntervalSince1970 ?? 0)" }

    func isPast(_ now: Date) -> Bool {
        guard !allDay else { return false }
        return (end ?? start.map { $0.addingTimeInterval(3600) }).map { $0 < now } ?? false
    }

    func isHappening(_ now: Date) -> Bool {
        guard !allDay, let start else { return false }
        return start <= now && now < (end ?? start.addingTimeInterval(3600))
    }
}

struct TodayResponse: Codable {
    var date: String
    var headline: String?
    var summary: String?
    var schedule: [ScheduleItem]
    var updatedAt: Date?
    var updates: [LiveUpdate]
}

struct Credentials: Codable, Equatable {
    var serverURL: URL
    var token: String
    var deviceId: String
}

/// Editable copy of a to-do used by the editor sheet.
struct TodoDraft: Identifiable {
    let id = UUID()
    var todoId: String?
    var title = ""
    var notes = ""
    var hasDeadline = false
    var dueAt = TodoDraft.defaultDeadline()
    var priority: Priority = .normal
    var fromAgent = false

    init(todo: Todo? = nil) {
        guard let todo else { return }
        todoId = todo.id
        title = todo.title
        notes = todo.notes ?? ""
        hasDeadline = todo.dueAt != nil
        dueAt = todo.dueAt ?? Self.defaultDeadline()
        priority = todo.priority
        fromAgent = todo.fromAgent
    }

    /// Today at 5 PM, or tomorrow at 9 AM if it's already past 4.
    static func defaultDeadline(now: Date = .now) -> Date {
        let cal = Calendar.current
        if cal.component(.hour, from: now) < 16 {
            return cal.date(bySettingHour: 17, minute: 0, second: 0, of: now)!
        }
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: now)!)!
    }

    var fields: [String: Any] {
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "notes": trimmedNotes.isEmpty ? NSNull() : trimmedNotes,
            "due_at": hasDeadline ? dueAt.ISO8601Format() : NSNull(),
            "priority": priority.rawValue,
        ]
    }
}

enum DueText {
    static func text(for due: Date, done: Bool = false, now: Date = .now) -> String {
        let cal = Calendar.current
        let time = due.formatted(date: .omitted, time: .shortened)
        if !done && due < now {
            return cal.isDateInToday(due) ? "Overdue · \(time)" : "Overdue · \(due.formatted(.dateTime.month(.abbreviated).day()))"
        }
        if cal.isDateInToday(due) { return "Today \(time)" }
        if cal.isDateInTomorrow(due) { return "Tomorrow \(time)" }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day, days < 7, days > 0 {
            return "\(due.formatted(.dateTime.weekday(.wide))) \(time)"
        }
        return due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    static func color(for todo: Todo, now: Date = .now) -> Color {
        guard let due = todo.dueAt, !todo.done else { return .secondary }
        if due < now { return .red }
        if Calendar.current.isDateInToday(due) { return .orange }
        return .secondary
    }
}
