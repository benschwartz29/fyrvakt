import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct PlannedTask: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var due: Date?
    var priority: PriorityLevel
    var include = true
    /// The line it came from, kept as the to-do's note.
    var source: String
}

/// Turns a pasted syllabus, email or brain dump into to-dos. Uses Apple Intelligence on the device
/// when it's available; otherwise reads it line by line. Either way nothing leaves the phone, and
/// dates are never made up: the model only copies the date phrase, and SmartCapture turns it into a date.
enum OnDeviceAI {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    static func plan(from text: String, now: Date = .now) async -> (tasks: [PlannedTask], usedModel: Bool) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return ([], false) }
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *), isAvailable, let tasks = await withTimeout(seconds: 20, { try await ModelPlanner.plan(text, now: now) }), !tasks.isEmpty {
            return (tasks, true)
        }
        #endif
        return (heuristic(text, now: now), false)
    }

    /// The model can be slow to wake (or still downloading): past the limit, fall back rather than spin.
    private static func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async -> T? {
        // Raced by hand: a task group would still wait for a model call that ignores cancellation.
        let gate = Gate<T>()
        return await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            let job = Task { gate.resolve(cont, with: try? await work()) }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                job.cancel()
                gate.resolve(cont, with: nil)
            }
        }
    }

    /// Lets exactly one of the racers finish the continuation.
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func resolve(_ cont: CheckedContinuation<T?, Never>, with value: T?) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            cont.resume(returning: value)
        }
    }

    /// One to-do per line or bullet.
    static func heuristic(_ text: String, now: Date) -> [PlannedTask] {
        text.components(separatedBy: .newlines).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^([-*•▪◦]|\d+[.)]|\[[ xX]?\])\s*"#, with: "", options: .regularExpression)
            guard line.count >= 3 else { return nil }
            return task(title: line, when: "", priority: nil, source: raw, now: now)
        }
    }

    static func task(title: String, when: String, priority: String?, source: String, now: Date) -> PlannedTask {
        var (clean, level) = SmartCapture.priority(title)
        var due: Date?
        if let p = SmartCapture.parse(when.isEmpty ? clean : "\(clean) \(when)", now: now) ?? SmartCapture.parse(source, now: now) {
            due = p.due
            if when.isEmpty { clean = p.title }
        }
        // SmartCapture knows relative phrases ("Friday 5pm"); the system date detector catches the rest ("Nov 12").
        if due == nil { due = detectDate(when.isEmpty ? source : when, now: now) }
        if level == nil, let priority { level = PriorityLevel(rawValue: priority.lowercased()) }
        return PlannedTask(title: String(clean.prefix(120)), due: due, priority: level ?? .normal,
                           source: source.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    static func detectDate(_ text: String, now: Date) -> Date? {
        guard let match = detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), var date = match.date else { return nil }
        // A bare date is due by the evening; a date that already passed this year means next year.
        if !text.contains(":"), !text.lowercased().contains("am"), !text.lowercased().contains("pm"),
           Calendar.current.component(.hour, from: date) == 12 {
            date = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: date) ?? date
        }
        if date < now.addingTimeInterval(-86_400), let next = Calendar.current.date(byAdding: .year, value: 1, to: date) { date = next }
        return date
    }

    /// Splits long text at line breaks into pieces the on-device model can take in one go.
    static func chunks(_ text: String, size: Int = 3000) -> [String] {
        var out: [String] = []
        var current = ""
        for line in text.components(separatedBy: .newlines) {
            if current.count + line.count > size, !current.isEmpty { out.append(current); current = "" }
            current += line + "\n"
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

#if canImport(FoundationModels)
@available(iOS 26, macOS 26, *)
@Generable
struct GeneratedPlan {
    @Guide(description: "Every task, assignment, exam or errand in the text, in order")
    var tasks: [GeneratedTask]
}

@available(iOS 26, macOS 26, *)
@Generable
struct GeneratedTask {
    @Guide(description: "A short imperative to-do title, under 60 characters")
    var title: String
    @Guide(description: "The date or time phrase exactly as written in the text (like \"Oct 30\" or \"next Friday 5pm\"), or empty if none")
    var when: String
    @Guide(description: "low, normal or high")
    var priority: String
}

@available(iOS 26, macOS 26, *)
private enum ModelPlanner {
    static func plan(_ text: String, now: Date) async throws -> [PlannedTask] {
        let today = now.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        var out: [PlannedTask] = []
        for chunk in OnDeviceAI.chunks(text) {
            let session = LanguageModelSession(instructions: """
                You turn text a student pastes (syllabi, emails, notes) into a to-do list. Today is \(today).
                Every bullet or line that is something to do becomes one task; don't skip any, including emails and errands.
                Skip headings like a course name on its own. Copy any date phrase exactly as written; never invent one.
                Exams and anything graded are high priority.
                """)
            let response = try await session.respond(to: chunk, generating: GeneratedPlan.self)
            out += response.content.tasks.map { g in
                OnDeviceAI.task(title: g.title, when: g.when, priority: g.priority, source: g.title + (g.when.isEmpty ? "" : " " + g.when), now: now)
            }
        }
        return out
    }
}
#endif
