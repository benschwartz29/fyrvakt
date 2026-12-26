import AppIntents
import SwiftUI
import WidgetKit

struct GlanceEntry: TimelineEntry {
    let date: Date
    let glance: Glance?
    let paired: Bool

    /// Lifts Instinct to the top of the Smart Stack when it matters right now: a ride on its way,
    /// time to leave, something overdue or questions waiting. Quiet otherwise.
    var relevance: TimelineEntryRelevance? {
        guard let g = glance else { return nil }
        if g.ride?.open == true { return TimelineEntryRelevance(score: 100, duration: 15 * 60) }
        if let leave = g.nextEvent?.leaveBy, leave.timeIntervalSince(date) < 30 * 60, leave.timeIntervalSince(date) > -10 * 60 {
            return TimelineEntryRelevance(score: 90, duration: 15 * 60)
        }
        if g.waitingCount > 0 { return TimelineEntryRelevance(score: 60, duration: 15 * 60) }
        if g.overdueCount > 0 { return TimelineEntryRelevance(score: 40, duration: 15 * 60) }
        return TimelineEntryRelevance(score: 5)
    }
}

/// Fetches its own data with the watch's key (shared via the app group), falling back to the
/// app's last cached glance. Entries every 15 minutes keep countdowns current between fetches.
struct GlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry {
        GlanceEntry(date: .now, glance: .sample, paired: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (GlanceEntry) -> Void) {
        let cached = GlanceCache.load()
        completion(GlanceEntry(date: .now, glance: context.isPreview ? (cached ?? .sample) : cached, paired: context.isPreview || CredentialStore.load() != nil))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GlanceEntry>) -> Void) {
        Task {
            let creds = CredentialStore.load()
            var glance = GlanceCache.load()
            if let creds, let fresh = try? await WatchAPI(creds).glance() {
                glance = fresh
                GlanceCache.save(fresh)
            }
            let now = Date.now
            var dates = (0...8).map { now.addingTimeInterval(Double($0) * 15 * 60) }
            // Also flip exactly when something becomes due or it's time to leave.
            // One second after the moment, so it already reads "overdue" / "leave now".
            // Fixed before the loop: dates.last changes as flips are appended, which would drop later ones.
            let horizon = dates.last!
            for key in [glance?.nextDue?.dueAt, glance?.nextEvent?.leaveBy].compactMap({ $0 }) where key > now && key < horizon {
                dates.append(key.addingTimeInterval(1))
            }
            // Paired means we hold a key; cached data alone (e.g. right after unpairing) doesn't count.
            let entries = dates.sorted().map { GlanceEntry(date: $0, glance: creds == nil ? nil : glance, paired: creds != nil) }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
        }
    }
}

// MARK: - "Next up" complication (deadline countdown, or leave-by when it's close)

struct NextUpView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry

    private var now: Date { entry.date }
    private var g: Glance? { entry.glance }
    private var leaveSoon: (ScheduleItem, Date)? {
        guard let ev = g?.nextEvent, let leave = ev.leaveBy, leave.timeIntervalSince(now) < 90 * 60, leave.timeIntervalSince(now) > -15 * 60 else { return nil }
        return (ev, leave)
    }
    private var due: Todo? { g?.nextDue }

    var body: some View {
        if !entry.paired {
            switch family {
            case .accessoryInline: Text("Open Fyrvakt to pair")
            default: Image(systemName: "light.beacon.max").widgetAccentable()
            }
        } else {
            switch family {
            case .accessoryCircular: circular
            case .accessoryCorner: corner
            case .accessoryInline: inline
            default: rectangular
            }
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if let (_, leave) = leaveSoon {
                    Image(systemName: "location.fill").font(.caption2).widgetAccentable()
                    Text(Countdown.short(leave, now: now)).font(.system(.body, design: .rounded).weight(.bold)).minimumScaleFactor(0.6)
                } else if let d = due?.dueAt {
                    Image(systemName: d < now ? "exclamationmark" : "checklist").font(.caption2).widgetAccentable()
                    Text(Countdown.short(d, now: now)).font(.system(.body, design: .rounded).weight(.bold)).minimumScaleFactor(0.6)
                } else {
                    Image(systemName: "checkmark").font(.title3.bold()).widgetAccentable()
                }
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    private var corner: some View {
        Image(systemName: leaveSoon != nil ? "location.fill" : "checklist")
            .font(.title3)
            .widgetAccentable()
            .widgetLabel {
                if let (_, leave) = leaveSoon { Text("Leave \(leave.formatted(date: .omitted, time: .shortened))") }
                else if let d = due?.dueAt { Text(Countdown.due(d, now: now)) }
                else { Text("All clear") }
            }
    }

    private var inline: some View {
        Group {
            if let (ev, leave) = leaveSoon {
                Text("Leave \(leave.formatted(date: .omitted, time: .shortened)) · \(ev.title)")
            } else if let t = due, let d = t.dueAt {
                Text("\(Countdown.short(d, now: now)) · \(t.title)")
            } else {
                Text("Nothing due")
            }
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let (ev, leave) = leaveSoon {
                Label(leave < now ? "Leave now" : "Leave by \(leave.formatted(date: .omitted, time: .shortened))", systemImage: "location.fill")
                    .font(.headline).widgetAccentable()
                Text(ev.title).lineLimit(1)
                Text(leave < now ? "\(Countdown.span(leave.timeIntervalSince(now))) late" : "in \(Countdown.span(leave.timeIntervalSince(now)))")
                    .foregroundStyle(.secondary)
            } else if let t = due, let d = t.dueAt {
                Text(Countdown.due(d, now: now)).font(.headline).widgetAccentable()
                Text(t.title).lineLimit(2)
                if let s = g?.agentStatus, !s.isStale(now), s.state != "idle" {
                    Text(s.label).foregroundStyle(.secondary).lineLimit(1)
                } else if let g, g.dueTodayCount > 1 {
                    Text("\(g.dueTodayCount) due today").foregroundStyle(.secondary)
                }
            } else {
                Label("All clear", systemImage: "checkmark.circle").font(.headline).widgetAccentable()
                Text(g?.agentStatus?.label ?? "Nothing due").foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fontDesign(.serif)
    }

    private var accessibilityText: String {
        if let (ev, leave) = leaveSoon { return "Leave by \(leave.formatted(date: .omitted, time: .shortened)) for \(ev.title)" }
        if let t = due, let d = t.dueAt { return "\(t.title), \(Countdown.due(d, now: now))" }
        return "Nothing due"
    }
}

struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextUp", provider: GlanceProvider()) { entry in
            NextUpView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Next up")
        .description("Your next deadline, or when to leave.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

// MARK: - "Get me home" complication (tap → confirm in the app)

struct GetMeHomeView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry

    var body: some View {
        let ride = entry.glance?.ride
        let open = ride?.open ?? false
        Group {
            switch family {
            case .accessoryCorner:
                Image(systemName: "house.fill").font(.title3).widgetAccentable()
                    .widgetLabel { Text(open ? ride!.label : "Get me home") }
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Label(open ? ride!.label : "Get me home", systemImage: "house.fill").font(.headline).widgetAccentable()
                    Text(open ? (ride?.note ?? "Your agent is on it") : "Tap to ask your agent").foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fontDesign(.serif)
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: open ? "car.fill" : "house.fill").font(.title3).widgetAccentable()
                }
            }
        }
        .widgetURL(URL(string: "instinct://ride"))
        .accessibilityLabel(open ? "Ride: \(ride!.label)" : "Get me home")
    }
}

struct GetMeHomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GetMeHome", provider: GlanceProvider()) { entry in
            GetMeHomeView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Get me home")
        .description("One tap to ask your agent for a ride home.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])
    }
}

// MARK: - "Waiting on you" complication

struct WaitingView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry

    var body: some View {
        let n = entry.glance?.waitingCount ?? 0
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Image(systemName: n > 0 ? "questionmark.bubble.fill" : "checkmark.bubble").font(.system(size: 14))
                        Text(n > 0 ? "\(n)" : "0").font(.system(size: 15, weight: .bold).monospacedDigit())
                    }
                }
                .widgetAccentable()
            case .accessoryInline:
                Text(n > 0 ? "\(n) waiting on you" : "Nothing waiting")
            case .accessoryCorner:
                Image(systemName: n > 0 ? "questionmark.bubble.fill" : "checkmark.bubble")
                    .widgetLabel(n > 0 ? "\(n) waiting" : "All answered")
            default:
                VStack(alignment: .leading, spacing: 1) {
                    Label("Waiting on you", systemImage: "questionmark.bubble.fill").font(.system(size: 12, weight: .semibold)).widgetAccentable()
                    Text(n == 0 ? "Nothing to answer" : n == 1 ? "1 question" : "\(n) questions").font(.system(size: 16, weight: .semibold))
                    if let p = entry.glance?.projectsNeedingYou, p > 0 { Text("\(p) project\(p == 1 ? "" : "s") need you").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .widgetURL(URL(string: "instinct://asks"))
        .accessibilityLabel(n > 0 ? "\(n) waiting on you" : "Nothing waiting on you")
    }
}

struct WaitingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Waiting", provider: GlanceProvider()) { entry in
            WaitingView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Waiting on you")
        .description("Questions and approvals from your agent. Tap to answer.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

// MARK: - Controls (Control Center and the Action button, watchOS 26)

@available(watchOS 26.0, *)
struct GetMeHomeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "control.ride") {
            // Opens the confirmation in the app: a ride is never requested without a second tap.
            ControlWidgetButton(action: OpenURLIntent(URL(string: "instinct://ride")!)) {
                Label("Get me home", systemImage: "house.fill")
            }
        }
        .displayName("Get me home")
    }
}

@available(watchOS 26.0, *)
struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "control.capture") {
            ControlWidgetButton(action: OpenURLIntent(URL(string: "instinct://capture")!)) {
                Label("New to-do", systemImage: "mic.fill")
            }
        }
        .displayName("New to-do")
    }
}

@main
struct InstinctComplications: WidgetBundle {
    var body: some Widget {
        NextUpWidget()
        GetMeHomeWidget()
        WaitingWidget()
        if #available(watchOS 26.0, *) {
            GetMeHomeControl()
            CaptureControl()
        }
    }
}
