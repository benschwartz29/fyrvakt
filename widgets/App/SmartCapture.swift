import Foundation

/// "call mom tomorrow 5pm" → ("call mom", tomorrow 5:00 PM). Same rules as the web app:
/// day words only count when used like a date (after on/by/due/this/next/until, at the end, or next
/// to a time), so "Monday meeting notes" and "SAT prep" stay text; bare numbers need "at"/am/pm.
enum SmartCapture {
    struct Result: Equatable { let title: String; let due: Date; let past: Bool }

    private static let timeRE = #"(?:(?:at|by|@)\s*)?(?:noon|midnight|\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}:\d{2})|(?:at|by|@)\s*\d{1,2}(?::\d{2})?"#
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// "pay rent !!" → ("pay rent", urgent). Markers only count as separate words, so "Hello!" and
    /// "urgent care" stay as typed: "!!"/"!urgent"/"asap" = urgent, "!"/"!high" = high, "!low" = low.
    static func priority(_ text: String) -> (title: String, priority: PriorityLevel?) {
        let rules: [(String, PriorityLevel)] = [
            (#"(?:^|\s)(?:!{2,}|!urgent|!asap|asap)(?=\s|$)"#, .urgent),
            (#"(?:^|\s)(?:!|!high|!important)(?=\s|$)"#, .high),
            (#"(?:^|\s)!low(?=\s|$)"#, .low),
        ]
        for (pattern, level) in rules {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = text as NSString
            if let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let rest = ns.replacingCharacters(in: m.range, with: " ")
                    .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return (rest, level) }
            }
        }
        return (text, nil)
    }

    static func parse(_ text: String, now: Date = .now, calendar cal: Calendar = .current) -> Result? {
        var s = " \(text) "
        var dayOffset: Int?
        var hour: Int?
        var minute = 0
        var rel: TimeInterval?
        var found = false

        func match(_ pattern: String) -> (NSTextCheckingResult, [String?])? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let ns = s as NSString
            guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let groups = (0..<m.numberOfRanges).map { i -> String? in
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            return (m, groups)
        }
        func remove(_ m: NSTextCheckingResult) {
            s = (s as NSString).replacingCharacters(in: m.range, with: " ")
            found = true
        }
        func test(_ pattern: String, _ str: String) -> Bool {
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?
                .firstMatch(in: str, range: NSRange(location: 0, length: (str as NSString).length)) != nil
        }
        func datey(_ m: NSTextCheckingResult, prefix: String?) -> Bool {
            let ns = s as NSString
            let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
            let after = ns.substring(from: m.range.location + m.range.length)
            return prefix != nil || after.trimmingCharacters(in: .whitespaces).isEmpty
                || test(#"^\s*(?:\#(timeRE))(?=\s)"#, after) || test(#"(?:\#(timeRE))$"#, before)
        }

        if let (m, g) = match(#"\s(?:in)\s+(\d{1,3})\s*(m|mins?|minutes?|h|hrs?|hours?|d|days?)(?=\s)"#),
           let n = Double(g[1] ?? ""), let u = g[2]?.lowercased().first {
            rel = n * (u == "m" ? 60 : u == "h" ? 3600 : 86400)
            remove(m)
        }
        if let (m, g) = match(#"\s(by\s+|due\s+|until\s+)?(today|tonight|tomorrow|tmrw|tmr)(?=\s)"#), let w = g[2]?.lowercased() {
            if w != "today" || datey(m, prefix: g[1]) {
                dayOffset = (w == "today" || w == "tonight") ? 0 : 1
                if w == "tonight" { hour = 21 }
                remove(m)
            }
        }
        if let (m, g) = match(#"\s(on\s+|this\s+|next\s+|by\s+|due\s+|until\s+)?(sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)(?:day|nesday|sday|urday)?(?=\s)"#),
           let w = g[2], datey(m, prefix: g[1]), let idx = weekdays.firstIndex(of: String(w.lowercased().prefix(3))) {
            var diff = (idx - (cal.component(.weekday, from: now) - 1) + 7) % 7
            let prefix = g[1]?.trimmingCharacters(in: .whitespaces).lowercased()
            if diff == 0 && prefix != "this" { diff = 7 }
            dayOffset = diff
            remove(m)
        }
        if let (m, g) = match(#"\s(?:at\s+|by\s+|@\s*)?(noon|midnight)(?=\s)"#), let w = g[1]?.lowercased() {
            hour = w == "noon" ? 12 : 23
            minute = w == "noon" ? 0 : 59
            remove(m)
        }
        if let (m, g) = match(#"\s(?:(?:at|by|@)\s*)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?=\s)|\s(?:at|by|@)\s*(\d{1,2})(?::(\d{2}))?(?=\s)|\s(\d{1,2}):(\d{2})(?=\s)"#) {
            var hh = Int(g[1] ?? g[4] ?? g[6] ?? "") ?? -1
            let mm = Int(g[2] ?? g[5] ?? g[7] ?? "0") ?? 0
            let ap = g[3]?.lowercased().first
            var ok = hh >= 0
            if ap != nil && (hh < 1 || hh > 12) { ok = false }
            if ap == "p" && hh < 12 { hh += 12 }
            if ap == "a" && hh == 12 { hh = 0 }
            if ap == nil && g[4] != nil && (1...7).contains(hh) { hh += 12 } // "at 5" usually means 5 PM
            if hh > 23 || mm > 59 { ok = false }
            if ok {
                hour = hh
                minute = mm
                remove(m)
            }
        }
        guard found else { return nil }
        var title = s.replacingOccurrences(of: #"\s+(by|due|on|at|@|until)\s*$"#, with: " ", options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }

        var due: Date
        if let rel {
            due = now.addingTimeInterval(rel)
        } else {
            guard hour != nil || dayOffset != nil else { return nil }
            let day = cal.date(byAdding: .day, value: dayOffset ?? 0, to: cal.startOfDay(for: now))!
            due = cal.date(bySettingHour: hour ?? 17, minute: hour == nil ? 0 : minute, second: 0, of: day)!
            if dayOffset == nil && due <= now { due = cal.date(byAdding: .day, value: 1, to: due)! }
        }
        return Result(title: title, due: due, past: due <= now)
    }
}
