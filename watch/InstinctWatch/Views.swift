import SwiftUI

// MARK: - Notebook look
// Dark paper, serif type, thin rules and one accent colour: the same feel as the iPhone and Mac apps.

enum Paper {
    // Modern (default): true black, system greys, like Apple's own watch apps. Notebook: warm dark paper.
    static var bg: Color { Theme.notebookStyle ? Color(red: 0.118, green: 0.114, blue: 0.106) : .black }
    static var card: Color { Theme.notebookStyle ? Color(red: 0.161, green: 0.153, blue: 0.145) : Color(white: 0.13) }
    static var ink: Color { Theme.notebookStyle ? Color(red: 0.957, green: 0.945, blue: 0.914) : .white }
    static var pencil: Color { Theme.notebookStyle ? Color(red: 0.69, green: 0.665, blue: 0.62) : Color(white: 0.62) }
    static var rule: Color { Color.white.opacity(Theme.notebookStyle ? 0.13 : 0.08) }
}

extension View {
    func paperCard(_ padding: CGFloat = 10) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Paper.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Paper.rule, lineWidth: 0.75))
    }
}

/// Small spaced capitals above a heading ("NEXT UP", "LEAVE BY 2:15").
struct Kicker: View {
    let text: String
    var color: Color = Theme.accent
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold, design: Theme.design))
            .kerning(0.9)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Paper.rule).frame(height: 0.5) }
}

struct PillStyle: ButtonStyle {
    var filled = true
    var tint: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: Theme.design))
            .foregroundStyle(filled ? Color.white : Paper.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(filled ? tint : Paper.card, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? Color.clear : Paper.rule, lineWidth: 0.75))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A card with a coloured rule down its left edge, like the briefing on the phone.
struct HeroCard<Footer: View>: View {
    let kicker: String
    let title: String
    var detail: String?
    var tint: Color = Theme.accent
    @ViewBuilder var footer: Footer

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Capsule().fill(tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Kicker(text: kicker, color: tint)
                Text(title)
                    .font(.system(size: 17, weight: .medium, design: Theme.design))
                    .foregroundStyle(Paper.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.system(size: 13, design: Theme.design).monospacedDigit())
                        .foregroundStyle(tint == Theme.accent ? Paper.pencil : tint)
                }
                footer
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .paperCard()
    }
}

extension HeroCard where Footer == EmptyView {
    init(kicker: String, title: String, detail: String? = nil, tint: Color = Theme.accent) {
        self.init(kicker: kicker, title: title, detail: detail, tint: tint) { EmptyView() }
    }
}

// MARK: - Pairing

struct PairView: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "light.beacon.max")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(Theme.accent)
                Text("Connect Fyrvakt")
                    .font(.system(size: 19, weight: .medium, design: Theme.design))
                    .foregroundStyle(Paper.ink)
                if let code = store.pairCode {
                    Text(code)
                        .font(.system(size: 22, weight: .semibold, design: Theme.design).monospacedDigit())
                        .kerning(1)
                        .foregroundStyle(Paper.ink)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(Paper.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Paper.rule, lineWidth: 0.75))
                        .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                    Text("On your iPhone open Fyrvakt → Settings → Apple Watch and enter this code.")
                        .font(.system(size: 13, design: Theme.design))
                        .foregroundStyle(Paper.pencil)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Waiting…").font(.system(size: 12, design: Theme.design).italic()).foregroundStyle(Paper.pencil)
                    }
                } else {
                    ProgressView()
                }
                if let e = store.error {
                    Text(e).font(.system(size: 12, design: Theme.design)).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @Environment(WatchStore.self) private var store
    @Binding var confirmRide: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let g = store.glance
            let leaveEvent: (ScheduleItem, Date)? = {
                guard let ev = g?.nextEvent, let leave = ev.leaveBy, leave.timeIntervalSince(now) < 3 * 3600,
                      leave.timeIntervalSince(now) > -30 * 60, ev.start.map({ $0 > now }) ?? true else { return nil }
                return (ev, leave)
            }()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Header(status: g?.agentStatus, now: now)

                    if let g, g.waitingCount > 0 {
                        NavigationLink { AsksView() } label: {
                            HeroCard(kicker: "Waiting on you", title: g.waitingCount == 1 ? "1 question" : "\(g.waitingCount) questions",
                                     detail: g.projectsNeedingYou > 0 ? "Includes \(g.projectsNeedingYou) project\(g.projectsNeedingYou == 1 ? "" : "s")" : "Tap to answer",
                                     tint: .orange)
                        }
                        .buttonStyle(.plain)
                    }

                    if let ride = g?.ride, ride.status != "cancelled" { RideCard(ride: ride) }
                    if let (ev, leave) = leaveEvent { LeaveCard(event: ev, leaveBy: leave, now: now) }
                    if let due = g?.nextDue {
                        NextDueCard(todo: due, now: now)
                    } else if g != nil {
                        HeroCard(kicker: "All clear", title: "Nothing due", detail: g.map { $0.openCount > 0 ? "\($0.openCount) open, none dated" : "Enjoy the day" })
                    }
                    if let ev = g?.nextEvent, leaveEvent == nil { EventRow(event: ev, now: now) }
                    if let u = g?.latestUrgent {
                        HeroCard(kicker: "Urgent", title: u.title, tint: .orange)
                    }

                    Hairline().padding(.vertical, 2)

                    NavigationLink {
                        DeadlinesView()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checklist").foregroundStyle(Theme.accent)
                            Text("Deadlines").font(.system(size: 15, weight: .medium, design: Theme.design)).foregroundStyle(Paper.ink)
                            Spacer(minLength: 0)
                            if let g, g.overdueCount > 0 {
                                Text("\(g.overdueCount)")
                                    .font(.system(size: 12, weight: .bold, design: Theme.design).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(Color.red, in: Capsule())
                            } else if let g {
                                Text("\(g.openCount)").font(.system(size: 14, design: Theme.design).monospacedDigit()).foregroundStyle(Paper.pencil)
                            }
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Paper.pencil)
                        }
                        .paperCard(11)
                    }
                    .buttonStyle(.plain)

                    MenuRow(symbol: "bell", title: "Updates", count: g?.unreadCount ?? 0) { UpdatesView() }
                    MenuRow(symbol: "folder", title: "Projects", count: g?.projectsNeedingYou ?? 0, countTint: .orange) { ProjectsView() }
                    MenuRow(symbol: "tram.fill", title: "Trains", count: 0) { TrainsView() }

                    if !(g?.ride?.open ?? false) {
                        Button { confirmRide = true } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "house").foregroundStyle(Theme.accent)
                                Text("Get me home")
                            }
                        }
                        .buttonStyle(PillStyle(filled: false))
                        .disabled(store.busy)
                    }

                    if let e = store.error {
                        Text(e).font(.system(size: 11, design: Theme.design)).foregroundStyle(.red)
                    }
                    Footer()
                }
                .padding(.horizontal, 2)
            }
            #if DEBUG
            .defaultScrollAnchor(CommandLine.arguments.contains("-bottom") ? .bottom : .top)
            #endif
        }
        .containerBackground(Paper.bg, for: .navigation)
        .navigationTitle("Fyrvakt")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { CaptureView() } label: { Image(systemName: "mic.fill").foregroundStyle(.white) }
                    .accessibilityLabel("New to-do or note")
            }
        }
        .refreshable { await store.refresh() }
        .confirmationDialog("Ask your agent to get you home?", isPresented: $confirmRide, titleVisibility: .visible) {
            Button("Get me home") { Task { await store.getMeHome() } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// A greeting, or what Instinct is doing right now.
private struct Header: View {
    let status: AgentStatus?
    let now: Date

    var body: some View {
        if let status {
            let stale = status.isStale(now)
            HStack(spacing: 6) {
                Circle()
                    .fill(stale || status.state == "idle" ? Paper.pencil : status.state == "error" ? .red : status.state == "done" ? .green : Theme.accent)
                    .frame(width: 6, height: 6)
                Text(status.label)
                    .font(.system(size: 13, design: Theme.design))
                    .foregroundStyle(stale ? Paper.pencil.opacity(0.7) : Paper.pencil)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .accessibilityLabel("Agent: \(status.label)\(stale ? ", a while ago" : "")")
        } else {
            Text(greeting)
                .font(.system(size: 14, design: Theme.design).italic())
                .foregroundStyle(Paper.pencil)
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<23: "Good evening"
        default: "Up late"
        }
    }
}

private struct RideCard: View {
    @Environment(WatchStore.self) private var store
    let ride: RideAction

    var body: some View {
        let tint: Color = ride.status == "failed" ? .red : .green
        HeroCard(
            kicker: "Get me home",
            title: ride.label,
            detail: ride.note ?? (ride.open ? "Sent \(ride.createdAt.formatted(date: .omitted, time: .shortened))" : nil),
            tint: tint
        ) {
            if ride.open {
                Button("Cancel request", role: .destructive) { Task { await store.cancelRide() } }
                    .font(.system(size: 13, design: Theme.design))
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                    .padding(.top, 2)
            }
        }
    }
}

private struct LeaveCard: View {
    let event: ScheduleItem
    let leaveBy: Date
    let now: Date

    var body: some View {
        let late = leaveBy < now
        let tint: Color = late ? .red : leaveBy.timeIntervalSince(now) < 15 * 60 ? .orange : Theme.accent
        HeroCard(
            kicker: late ? "Leave now" : "Leave by \(leaveBy.formatted(date: .omitted, time: .shortened))",
            title: event.title,
            detail: late ? "\(Countdown.span(leaveBy.timeIntervalSince(now))) late" : "in \(Countdown.span(leaveBy.timeIntervalSince(now)))",
            tint: tint
        )
    }
}

private struct NextDueCard: View {
    @Environment(WatchStore.self) private var store
    let todo: Todo
    let now: Date

    var body: some View {
        let overdue = todo.isOverdue(now)
        let tint: Color = overdue ? .red : Theme.accent
        HeroCard(
            kicker: overdue ? "Overdue" : "Next up",
            title: todo.title,
            detail: todo.dueAt.map { Countdown.due($0, now: now) },
            tint: tint
        ) {
            Button {
                Task { await store.markDone(todo) }
            } label: {
                Label("Done", systemImage: "checkmark")
            }
            .buttonStyle(PillStyle(filled: true, tint: tint))
            .doubleTapAction()
            .padding(.top, 4)
        }
    }
}

private struct EventRow: View {
    let event: ScheduleItem
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Kicker(text: "Next on your schedule", color: Paper.pencil)
            Text(event.title)
                .font(.system(size: 15, weight: .medium, design: Theme.design))
                .foregroundStyle(Paper.ink)
                .lineLimit(2)
            if let start = event.start {
                Text(start > now ? "\(start.formatted(date: .omitted, time: .shortened)) · in \(Countdown.span(start.timeIntervalSince(now)))" : "Now")
                    .font(.system(size: 12, design: Theme.design).italic().monospacedDigit())
                    .foregroundStyle(Paper.pencil)
            }
        }
        .padding(.horizontal, 2)
    }
}

private struct Footer: View {
    @Environment(WatchStore.self) private var store
    @State private var confirmUnpair = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let t = store.lastSync {
                Text("Updated \(t.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 11, design: Theme.design).italic())
                    .foregroundStyle(Paper.pencil.opacity(0.8))
            }
            Button("Unpair this watch", role: .destructive) { confirmUnpair = true }
                .font(.system(size: 11, design: Theme.design))
                .buttonStyle(.plain)
                .foregroundStyle(Paper.pencil)
        }
        .padding(.top, 4)
        .padding(.horizontal, 2)
        .confirmationDialog("Unpair this watch?", isPresented: $confirmUnpair) {
            Button("Unpair", role: .destructive) { Task { await store.unpair() } }
        }
    }
}

// MARK: - Deadlines

struct DeadlinesView: View {
    @Environment(WatchStore.self) private var store

    private struct Group_: Identifiable {
        let id: String
        let title: String
        let color: Color
        let items: [Todo]
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let todos = (store.glance?.todos ?? []).sorted {
                switch ($0.dueAt, $1.dueAt) {
                case let (a?, b?): a < b
                case (nil, _?): false
                case (_?, nil): true
                default: $0.title < $1.title
                }
            }
            let cal = Calendar.current
            let groups = [
                Group_(id: "overdue", title: "Overdue", color: .red, items: todos.filter { $0.isOverdue(now) }),
                Group_(id: "today", title: "Today", color: Theme.accent, items: todos.filter { !$0.isOverdue(now) && ($0.dueAt.map { cal.isDateInToday($0) } ?? false) }),
                Group_(id: "later", title: "Later", color: Paper.pencil, items: todos.filter { !$0.isOverdue(now) && ($0.dueAt.map { !cal.isDateInToday($0) } ?? false) }),
                Group_(id: "undated", title: "No date", color: Paper.pencil, items: todos.filter { $0.dueAt == nil }),
            ].filter { !$0.items.isEmpty }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !store.recentlyDone.isEmpty {
                        Kicker(text: "Just done", color: .green).padding(.bottom, 4)
                        ForEach(Array(store.recentlyDone.values), id: \.id) { t in
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                Text(t.title)
                                    .font(.system(size: 14, design: Theme.design))
                                    .strikethrough()
                                    .foregroundStyle(Paper.pencil)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Button("Undo") { Task { await store.undo(t) } }
                                    .font(.system(size: 13, weight: .semibold, design: Theme.design))
                                    .foregroundStyle(Theme.accent)
                                    .buttonStyle(.plain)
                            }
                            .padding(.vertical, 6)
                            Hairline()
                        }
                        Color.clear.frame(height: 10)
                    }
                    if groups.isEmpty && store.recentlyDone.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "light.beacon.max").font(.system(size: 20)).foregroundStyle(Theme.accent)
                            Text("All clear").font(.system(size: 17, weight: .medium, design: Theme.design)).foregroundStyle(Paper.ink)
                            Text("Nothing waiting on you.").font(.system(size: 13, design: Theme.design)).foregroundStyle(Paper.pencil)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                    }
                    ForEach(groups) { group in
                        Kicker(text: group.title, color: group.color).padding(.top, 8).padding(.bottom, 2)
                        ForEach(group.items) { t in
                            TodoRow(todo: t, now: now) { Task { await store.markDone(t) } }
                            Hairline()
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .containerBackground(Paper.bg, for: .navigation)
        .navigationTitle("Deadlines")
    }
}

private struct TodoRow: View {
    let todo: Todo
    let now: Date
    let action: () -> Void

    var body: some View {
        let overdue = todo.isOverdue(now)
        let ring: Color = overdue || todo.priority == "urgent" ? .red : Theme.accent
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Circle()
                    .strokeBorder(ring, lineWidth: 1.5)
                    .frame(width: 18, height: 18)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(todo.title)
                        .font(.system(size: 15, design: Theme.design))
                        .foregroundStyle(Paper.ink)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    if let due = todo.dueAt {
                        Text(Countdown.due(due, now: now))
                            .font(.system(size: 12, design: Theme.design).italic().monospacedDigit())
                            .foregroundStyle(overdue ? Color.red : Paper.pencil)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Marks it done")
    }
}
