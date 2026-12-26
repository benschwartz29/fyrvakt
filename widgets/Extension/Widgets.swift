import AppIntents
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Data

struct Entry: TimelineEntry {
    let date: Date
    let glance: Glance?
    let paired: Bool
}

/// Fetches with this phone's widget key (shared with the app via the app group), falls back to the
/// last cached data, and adds entries every 15 minutes so countdowns stay right between fetches.
struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, glance: .sample, paired: true) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        let cached = GlanceCache.load()
        completion(Entry(date: .now, glance: context.isPreview ? (cached ?? .sample) : cached,
                         paired: context.isPreview || CredentialStore.load() != nil))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            let creds = CredentialStore.load()
            var glance = GlanceCache.load()
            if let creds, let fresh = try? await WatchAPI(creds).glance() {
                glance = fresh
                GlanceCache.save(fresh)
            }
            let now = Date.now
            var dates = (0...8).map { now.addingTimeInterval(Double($0) * 15 * 60) }
            // Fixed before the loop: dates.last changes as flips are appended, which would drop later ones.
            let horizon = dates.last!
            for key in [glance?.nextDue?.dueAt, glance?.nextEvent?.leaveBy, glance?.nextEvent?.start].compactMap({ $0 })
            where key > now && key < horizon {
                dates.append(key.addingTimeInterval(1))
            }
            let entries = dates.sorted().map { Entry(date: $0, glance: creds == nil ? nil : glance, paired: creds != nil) }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
        }
    }
}

// MARK: - Helpers

private extension Glance {
    func leaveSoon(_ now: Date) -> (ScheduleItem, Date)? {
        guard let ev = nextEvent, let leave = ev.leaveBy,
              leave.timeIntervalSince(now) < 90 * 60, leave.timeIntervalSince(now) > -15 * 60 else { return nil }
        return (ev, leave)
    }

    func openTodos(_ now: Date) -> [Todo] {
        todos.filter { !$0.done && ($0.snoozedUntil.map { $0 <= now } ?? true) }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
    }
}

private func dueColor(_ due: Date?, _ now: Date) -> Color {
    guard let due else { return .secondary }
    if due < now { return .red }
    return Calendar.current.isDate(due, inSameDayAs: now) ? .orange : .secondary
}

/// "due in 2h 10m" / "1d overdue" style text, correct at the entry's time.
private func dueLine(_ due: Date, _ now: Date) -> some View {
    Text(Countdown.due(due, now: now))
        .font(.caption.weight(.semibold).monospacedDigit())
        .foregroundStyle(dueColor(due, now))
}

private struct NotPaired: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "light.beacon.max").font(.title3).foregroundStyle(.tint)
            Text("Open Fyrvakt to connect").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SnoozeButton: View {
    let todo: Todo

    var body: some View {
        Button(intent: SnoozeTodoIntent(todoId: todo.id, preset: "tomorrow")) {
            Image(systemName: "moon.zzz")
                .font(.caption.weight(.semibold))
                .frame(width: 26, height: 26)
                .background(.secondary.opacity(0.15), in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Snooze \(todo.title) until tomorrow morning")
    }
}

extension View {
    /// Warm paper in full colour; the system's tint treatment on tinted and clear Home Screens.
    func paperWidgetBackground() -> some View { modifier(PaperWidgetBackground()) }
}

private struct PaperWidgetBackground: ViewModifier {
    @Environment(\.widgetRenderingMode) private var mode
    func body(content: Content) -> some View {
        if mode == .fullColor {
            content.containerBackground(for: .widget) {
                Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
                    ? UIColor(red: 0.16, green: 0.157, blue: 0.15, alpha: 1)
                    : UIColor(red: 0.988, green: 0.984, blue: 0.972, alpha: 1) })
            }
        } else {
            content.containerBackground(.fill.tertiary, for: .widget)
        }
    }
}

private struct DoneButton: View {
    let todo: Todo

    var body: some View {
        Button(intent: CompleteTodoIntent(todoId: todo.id)) {
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .frame(width: 26, height: 26)
                .background(.tint.opacity(0.18), in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityLabel("Mark \(todo.title) done")
    }
}

// MARK: - "Up next" (Home Screen small/medium + Lock Screen)

struct UpNextView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    private var now: Date { entry.date }
    private var g: Glance? { entry.glance }

    var body: some View {
        if !entry.paired {
            switch family {
            case .accessoryInline: Text("Open Fyrvakt")
            case .accessoryCircular, .accessoryRectangular: Image(systemName: "light.beacon.max")
            default: NotPaired()
            }
        } else {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .accessoryInline: inline
            case .systemMedium: medium
            default: small
            }
        }
    }

    // Lock Screen ----------------------------------------------------------

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if let (_, leave) = g?.leaveSoon(now) {
                    Image(systemName: "figure.walk").font(.caption2)
                    Text(Countdown.short(leave, now: now)).font(.system(.title3, design: .rounded).weight(.bold)).minimumScaleFactor(0.6)
                } else if let due = g?.nextDue?.dueAt {
                    Image(systemName: due < now ? "exclamationmark" : "checklist").font(.caption2)
                    Text(Countdown.short(due, now: now)).font(.system(.title3, design: .rounded).weight(.bold)).minimumScaleFactor(0.6)
                } else {
                    Image(systemName: "checkmark").font(.title2.bold())
                }
            }
            .widgetAccentable()
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let (ev, leave) = g?.leaveSoon(now) {
                Label(leave < now ? "Leave now" : "Leave by \(leave.formatted(date: .omitted, time: .shortened))", systemImage: "figure.walk")
                    .font(.headline).widgetAccentable()
                Text(ev.title).lineLimit(1)
                Text(leave < now ? "\(Countdown.span(leave.timeIntervalSince(now))) late" : "in \(Countdown.span(leave.timeIntervalSince(now)))")
                    .foregroundStyle(.secondary)
            } else if let t = g?.nextDue, let due = t.dueAt {
                Text(Countdown.due(due, now: now)).font(.headline).widgetAccentable()
                Text(t.title).lineLimit(2)
            } else {
                Label("All clear", systemImage: "checkmark.circle").font(.headline).widgetAccentable()
                Text(g?.agentStatus?.label ?? "Nothing due").foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inline: some View {
        Group {
            if let (ev, leave) = g?.leaveSoon(now) {
                Text("Leave \(leave.formatted(date: .omitted, time: .shortened)) · \(ev.title)")
            } else if let t = g?.nextDue, let due = t.dueAt {
                Text("\(Countdown.short(due, now: now)) · \(t.title)")
            } else {
                Text("Nothing due")
            }
        }
    }

    // Home Screen ----------------------------------------------------------

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Next up", systemImage: "light.beacon.max").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                Spacer()
                if let n = g?.overdueCount, n > 0 {
                    Text("\(n)").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(.red, in: Capsule())
                }
            }
            if let t = g?.nextDue, let due = t.dueAt {
                Text(t.title).font(.headline).lineLimit(3).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 6) {
                    dueLine(due, now)
                    Spacer()
                    SnoozeButton(todo: t)
                    DoneButton(todo: t)
                }
            } else {
                Spacer()
                Label("All clear", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                Text("Nothing due").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var medium: some View {
        HStack(alignment: .top, spacing: 14) {
            small.frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    // Puts a live countdown on the Lock Screen and Dynamic Island.
                    Button(intent: StartCountdownIntent()) {
                        Image(systemName: "timer").font(.caption.weight(.semibold))
                            .frame(width: 24, height: 24).background(.tint.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.tint)
                    .offset(x: 0, y: 18)
                    .accessibilityLabel("Start a Live Activity countdown")
                }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if let (ev, leave) = g?.leaveSoon(now) {
                    Label(leave < now ? "Leave now" : "Leave \(leave.formatted(date: .omitted, time: .shortened))", systemImage: "figure.walk")
                        .font(.caption.weight(.bold)).foregroundStyle(leave < now ? .red : .orange)
                    Text(ev.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                } else if let ev = g?.nextEvent, let start = ev.start {
                    Label(start > now ? start.formatted(date: .omitted, time: .shortened) : "Now", systemImage: "calendar")
                        .font(.caption.weight(.bold)).foregroundStyle(.tint)
                    Text(ev.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if let loc = ev.location { Text(loc).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                } else {
                    Label("Schedule", systemImage: "calendar").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    Text("Nothing else today").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let s = g?.agentStatus {
                    let stale = s.isStale(now)
                    HStack(spacing: 4) {
                        Circle().fill(stale || s.state == "idle" ? Color.gray : .green).frame(width: 6, height: 6)
                        Text(s.label).lineLimit(1)
                    }
                    .font(.caption2).foregroundStyle(stale ? .secondary : .primary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct UpNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "UpNext", provider: Provider()) { entry in
            UpNextView(entry: entry)
                .paperWidgetBackground()
                .tint(Theme.accent)
                .fontDesign(.serif)
                .widgetURL(URL(string: "instinct-widgets://open"))
        }
        .configurationDisplayName("Next up")
        .description("Your next deadline with a countdown, or when to leave. Tap ✓ to finish it.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - "Today" agenda (large Home Screen widget)

struct TodayView: View {
    let entry: Entry
    private var now: Date { entry.date }

    var body: some View {
        if !entry.paired { NotPaired() } else if let g = entry.glance {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(now.formatted(.dateTime.weekday(.wide).month().day())).font(.headline)
                    Spacer()
                    Button(intent: RefreshGlanceIntent()) { Image(systemName: "arrow.clockwise").font(.caption) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                if let (ev, leave) = g.leaveSoon(now) {
                    Label("Leave by \(leave.formatted(date: .omitted, time: .shortened)) · \(ev.title)", systemImage: "figure.walk")
                        .font(.caption.weight(.bold)).foregroundStyle(.orange).lineLimit(1)
                }
                if let ride = g.ride, ride.open {
                    Label("\(ride.label)\(ride.note.map { " · \($0)" } ?? "")", systemImage: "house.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green).lineLimit(1)
                }

                Text("DEADLINES").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                let todos = g.openTodos(now).prefix(4)
                if todos.isEmpty { Text("All clear").font(.subheadline).foregroundStyle(.secondary) }
                ForEach(Array(todos), id: \.id) { t in
                    HStack(spacing: 8) {
                        Button(intent: CompleteTodoIntent(todoId: t.id)) {
                            Image(systemName: "circle").font(.body).foregroundStyle(t.isOverdue(now) ? .red : .secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Mark \(t.title) done")
                        Text(t.title).font(.subheadline).lineLimit(1)
                        Spacer(minLength: 4)
                        if let due = t.dueAt {
                            Text(Countdown.short(due, now: now)).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(dueColor(due, now))
                        }
                        Button(intent: SnoozeTodoIntent(todoId: t.id, preset: "tomorrow")) {
                            Image(systemName: "moon.zzz").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Snooze \(t.title) until tomorrow morning")
                    }
                }

                let events = (g.events ?? g.nextEvent.map { [$0] } ?? []).prefix(3)
                if !events.isEmpty {
                    Text("COMING UP").font(.caption2.weight(.bold)).foregroundStyle(.secondary).padding(.top, 2)
                    ForEach(Array(events.enumerated()), id: \.offset) { _, ev in
                        HStack(spacing: 8) {
                            Text(ev.start.map { $0.formatted(date: .omitted, time: .shortened) } ?? "All day")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
                            Text(ev.title).font(.subheadline).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        } else {
            NotPaired()
        }
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Today", provider: Provider()) { entry in
            TodayView(entry: entry)
                .paperWidgetBackground()
                .tint(Theme.accent)
                .fontDesign(.serif)
                .widgetURL(URL(string: "instinct-widgets://open"))
        }
        .configurationDisplayName("Today")
        .description("Your deadlines and what's coming up. Tap a circle to check one off.")
        .supportedFamilies([.systemLarge])
    }
}

// MARK: - Get me home (Lock Screen shortcut → confirm in the app)

struct GetMeHomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GetMeHome", provider: Provider()) { entry in
            let ride = entry.glance?.ride
            let open = ride?.open ?? false
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: open ? "car.fill" : "house.fill").font(.title2).widgetAccentable()
            }
            .containerBackground(.fill.tertiary, for: .widget)
                .tint(Theme.accent)
                .fontDesign(.serif)
            .widgetURL(URL(string: "instinct-widgets://ride"))
            .accessibilityLabel(open ? "Ride: \(ride!.label)" : "Get me home")
        }
        .configurationDisplayName("Get me home")
        .description("One tap to ask your agent for a ride home.")
        .supportedFamilies([.accessoryCircular])
    }
}

@main
struct InstinctWidgetBundle: WidgetBundle {
    var body: some Widget {
        UpNextWidget()
        TodayWidget()
        GetMeHomeWidget()
        InstinctLiveActivity()
        if #available(iOS 18, *) {
            GetMeHomeControl()
            NewTodoControl()
            NoteControl()
        }
    }
}
