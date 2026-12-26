import SwiftUI

// Projects, shared captures, assignment requirements, preferences and delivery status (bridge v5).
// Every field the bridge might leave out is optional, so an older bridge still decodes.

/// One step in a request's history: received, started, waiting, succeeded, failed or cancelled.
struct RequestStage: Decodable, Hashable {
    var stage: String
    var note: String?
    var error: String?
    var at: Date?

    var label: String {
        switch stage {
        case "received": "Received"
        case "started": "Started"
        case "waiting": "Waiting"
        case "succeeded": "Done"
        case "failed": "Failed"
        case "cancelled": "Cancelled"
        default: stage.capitalized
        }
    }
    var symbol: String {
        switch stage {
        case "received": "tray.and.arrow.down"
        case "started": "play.circle"
        case "waiting": "hourglass"
        case "succeeded": "checkmark.circle.fill"
        case "failed": "exclamationmark.triangle.fill"
        case "cancelled": "xmark.circle"
        default: "circle"
        }
    }
    var tint: Color {
        switch stage {
        case "succeeded": .green
        case "failed": .red
        case "waiting": .orange
        case "cancelled": .secondary
        default: .accentColor
        }
    }
}

struct ScheduleConflict: Decodable, Hashable {
    struct AgentVersion: Decodable, Hashable {
        var title: String?
        var start: Date?
        var end: Date?
        var location: String?
    }
    var agent: AgentVersion?
    var removedByAgent: Bool?
    var at: Date?

    var summary: String {
        if removedByAgent == true { return "Your agent's calendar no longer has this. Your version is kept." }
        guard let a = agent else { return "Your agent has a different version." }
        var parts: [String] = []
        if let t = a.title { parts.append(t) }
        if let s = a.start { parts.append(Fmt.time(s) + (a.end.map { "–" + Fmt.time($0) } ?? "")) }
        if let l = a.location { parts.append(l) }
        return "Your agent's version: " + parts.joined(separator: " · ")
    }
}

// MARK: - Projects

struct ProjectFile: Decodable, Hashable {
    var label: String
    var url: URL?
    var captureId: String?
}

struct ProjectAsk: Decodable, Hashable, Identifiable {
    var id: String
    var kind: String
    var title: String
    var state: String
}

struct ProjectItem: Decodable, Identifiable, Hashable {
    var id: String
    var title: String
    var goal: String?
    var nextStep: String?
    var blockers: [String]?
    var files: [ProjectFile]?
    var waitingOn: String?
    var result: String?
    var state: String
    var displayState: String?
    var open: Bool?
    var asks: [ProjectAsk]?
    var cancelRequested: Bool?
    var history: [RequestStage]?
    var createdAt: Date?
    var updatedAt: Date?

    var shown: ProjectState { ProjectState(rawValue: displayState ?? state) ?? .working }
    var isOpen: Bool { open ?? ![.finished, .failed, .cancelled].contains(shown) }
}

enum ProjectState: String {
    case working, needsYou = "needs_you", waiting, finished, failed, cancelled

    var label: String {
        switch self {
        case .working: "Working"
        case .needsYou: "Needs your answer"
        case .waiting: "Waiting on someone else"
        case .finished: "Finished"
        case .failed: "Couldn't finish"
        case .cancelled: "Cancelled"
        }
    }
    var symbol: String {
        switch self {
        case .working: "gearshape.2"
        case .needsYou: "questionmark.bubble.fill"
        case .waiting: "hourglass"
        case .finished: "checkmark.seal.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "xmark.circle"
        }
    }
    var tint: Color {
        switch self {
        case .working: .accentColor
        case .needsYou: .orange
        case .waiting: .purple
        case .finished: .green
        case .failed: .red
        case .cancelled: .secondary
        }
    }
}

// MARK: - Captures

struct CaptureFileInfo: Decodable, Hashable, Identifiable {
    var idx: Int
    var filename: String
    var mime: String
    var size: Int
    var id: Int { idx }
    var isImage: Bool { mime.hasPrefix("image/") }
}

struct CaptureItem: Decodable, Identifiable, Hashable {
    var id: String
    var kind: String
    var request: String?
    var requestVia: String?
    var title: String?
    var sourceUrl: String?
    var textContent: String?
    var files: [CaptureFileInfo]?
    var capturedAt: Date?
    var receivedAt: Date?
    var handled: Bool?
    var agentNote: String?
    var history: [RequestStage]?

    var symbol: String {
        switch kind {
        case "screenshot": "camera.viewfinder"
        case "photo": "photo"
        case "pdf": "doc.richtext"
        case "link": "link"
        case "text": "text.quote"
        default: "doc"
        }
    }
    var heading: String {
        if let t = title, !t.isEmpty { return t }
        if let u = sourceUrl, let host = URL(string: u)?.host() { return host }
        if let f = files?.first { return f.filename }
        return kind.capitalized
    }
}

// MARK: - Assignments

struct AssignmentSource: Decodable, Hashable {
    var label: String?
    var url: URL?
    var instructor: String?
}

struct AssignmentRevision: Decodable, Hashable, Identifiable {
    var revision: Int
    var requirements: String
    var source: AssignmentSource?
    var verifiedAt: Date?
    var changeNote: String?
    var createdAt: Date?
    var superseded: Bool
    var id: Int { revision }
}

struct AssignmentItem: Decodable, Hashable, Identifiable {
    var id: String
    var todoId: String
    var course: String
    var requirements: String
    var source: AssignmentSource?
    var verifiedAt: Date?
    var dueTimeKnown: Bool?
    var completion: String
    var revision: Int
    var revisions: [AssignmentRevision]?
}

enum Completion: String, CaseIterable, Identifiable {
    case unknown, notStarted = "not_started", inProgress = "in_progress", submittedUnconfirmed = "submitted_unconfirmed", confirmedDone = "confirmed_done"
    var id: Self { self }
    var label: String {
        switch self {
        case .unknown: "Unknown"
        case .notStarted: "Not started"
        case .inProgress: "In progress"
        case .submittedUnconfirmed: "Submitted, not confirmed"
        case .confirmedDone: "Confirmed done"
        }
    }
}

// MARK: - Preferences

struct PreferenceItem: Decodable, Hashable, Identifiable {
    var id: String
    var category: String
    var label: String
    var value: String
    var status: String
    var source: String?
    var confirmedAt: Date?
    var confirmed: Bool { status == "confirmed" }
}

struct PreferencesData: Decodable {
    var preferences: [PreferenceItem]
    var permissions: [String: String]
}

enum PreferenceCategory: String, CaseIterable, Identifiable {
    case sizes, fit, address, travel, notifications, other
    var id: Self { self }
    var label: String {
        switch self {
        case .sizes: "Sizes"
        case .fit: "Fit"
        case .address: "Delivery addresses"
        case .travel: "Travel"
        case .notifications: "Notification privacy"
        case .other: "Other"
        }
    }
    var symbol: String {
        switch self {
        case .sizes: "ruler"
        case .fit: "tshirt"
        case .address: "shippingbox"
        case .travel: "figure.walk"
        case .notifications: "bell.badge"
        case .other: "slider.horizontal.3"
        }
    }
    var placeholder: (label: String, value: String) {
        switch self {
        case .sizes: ("Shoe", "US 10")
        case .fit: ("Jeans", "Slim, 32×32")
        case .address: ("Label", "Home, front desk")
        case .travel: ("Default", "Walk under 1 mile")
        case .notifications: ("Lock Screen", "Hide titles")
        case .other: ("Name", "Value")
        }
    }
}

// MARK: - Delivery

struct DeliveryData: Decodable {
    var latestCursor: String?
    var acknowledgedAt: Date?
    var queued: Int
    var agentLastCheckedAt: Date?
    var serverTime: Date?
    var actions: [RideItem]
    var captures: [CaptureItem]
}
