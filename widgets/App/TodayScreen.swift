import MapKit
import SwiftUI

struct TodayScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaceResolver.self) private var places
    @Environment(ThemeStore.self) private var theme
    @AppStorage("focusMode", store: UserDefaults(suiteName: Config.appGroup)) private var focus = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let now = ctx.date
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if Theme.notebookStyle, let s = store.today?.agentStatus { StatusStrip(status: s, now: now) }
                        header(now)
                        if let e = store.error { ErrorBanner(text: e) }
                        if focus {
                            FocusView(now: now)
                        } else if Theme.notebookStyle {
                            LeaveBanner(now: now)
                            RideCard()
                            WaitingOnYouSection()
                            ProjectsSection()
                            if theme.showLive { LiveNowSection(now: now) }
                            if theme.showBriefing { Briefing() }
                            QuickCapture().id("capture")
                            if theme.showSchedule { ScheduleSection(now: now) }
                            DueTodaySection(now: now)
                            if theme.showWins { WinsCard(now: now) }
                            if theme.showUpdates { UpdatesSection(now: now) }
                        } else {
                            // Calm: one thing that matters now, a row of chips for everything waiting,
                            // then the day as a single timeline.
                            NowCard(now: now)
                            AttentionChips(now: now)
                            QuickCapture().id("capture")
                            if theme.showLive { LiveNowSection(now: now) }
                            if theme.showSchedule { DayTimeline(now: now) }
                            if theme.showBriefing { Briefing() }
                            if theme.showWins { WinsCard(now: now) }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(.horizontal) // exactly the screen width, so nothing can make the page scroll sideways
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .background(ThemedBackground())
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await store.refresh(full: true) }
                // A shortcut asked for the capture box: make sure it's on screen.
                .onChange(of: store.captureRequest) { _, r in
                    guard r != nil else { return }
                    if focus { focus = false }
                    withAnimation(.snappy) { proxy.scrollTo("capture", anchor: UnitPoint(x: 0.5, y: 0.25)) }
                }
                }
            }
            .hiddenNavBar()
            .task(id: "\(store.today?.schedule.map(\.id).joined() ?? "")|\(store.settings?.home?.address ?? "")") {
                // Distances only if location is already allowed (no surprise prompt on Today).
                if store.location.status != .notDetermined && !store.location.denied { _ = await store.location.current(timeout: 6) }
                await places.resolve(store.today?.schedule ?? [], near: store.location.last, home: store.settings?.home)
                // Real travel times for today's legs, for Instinct's leave-by times.
                await TravelSync.run(store: store, places: places)
            }
            .onChange(of: store.mapPlaces, initial: true) { _, p in places.learn(p) }
        }
    }

    private func header(_ now: Date) -> some View {
        let nb = Theme.notebookStyle
        let needsYou = store.projects.contains { $0.shown == .needsYou }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if nb {
                    Text(focus ? "Focus mode" : greeting(now))
                        .font(.system(.subheadline, design: .serif).italic())
                        .foregroundStyle(Color.pencil)
                } else {
                    // The Fyrvakt mark: a small lit lamp beside the greeting.
                    Label {
                        Text(focus ? "Focus mode" : greeting(now)).font(.subheadline.weight(.semibold))
                    } icon: {
                        Image(systemName: "light.beacon.max.fill").foregroundStyle(Color(red: 1, green: 0.78, blue: 0.38))
                    }
                    .foregroundStyle(theme.accentColor)
                }
                Spacer()
                if nb {
                    Button {
                        withAnimation(.snappy) { focus.toggle() }
                    } label: {
                        Label("Focus", systemImage: "scope")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .foregroundStyle(focus ? Color.white : Color.primary)
                            .background(focus ? theme.accentColor : Color.cardBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(focus ? Color.clear : Color.rule, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                } else {
                    // An icon, like its neighbours, so the header fits on every iPhone.
                    HeaderIcon(symbol: "scope", label: focus ? "Leave focus mode" : "Focus mode", dot: false) {
                        withAnimation(.snappy) { focus.toggle() }
                    }
                    .foregroundStyle(focus ? theme.accentColor : Color.primary)
                }
                if nb { LivePill(lastSync: store.lastSync) }
                HeaderIcon(symbol: "square.grid.2x2", label: "Workspace") { store.showingWorkspace = true }
                HeaderIcon(symbol: "tray.full", label: "Activity", dot: needsYou) { store.activitySection = needsYou ? .projects : .requests; store.showingActivity = true }
                #if os(iOS)
                HeaderIcon(symbol: "gearshape", label: "Settings") { store.showingSettings = true }
                #endif
            }
            Text(focus ? "Next up" : now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(nb ? .system(size: 34, weight: .medium, design: .serif) : .system(size: 34, weight: .bold))
                .tracking(nb ? 0 : -0.5)
                .padding(.top, 2)
            if !nb, let s = store.today?.agentStatus, !s.isStale(now), s.state != "idle" {
                // What Instinct is doing, only while it's fresh: no grey strip of old news.
                HStack(spacing: 6) {
                    Circle().fill(s.state == "error" ? Color.red : s.state == "done" ? Color.green : theme.accentColor).frame(width: 6, height: 6)
                    Text(s.label).font(.footnote).foregroundStyle(Color.pencil).lineLimit(1)
                }
                .padding(.top, 2)
            }
        }
        .padding(.top, 8)
    }

    private func greeting(_ now: Date) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<23: "Good evening"
        default: "Up late"
        }
    }
}

struct ErrorBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "wifi.exclamationmark")
            .font(.footnote).foregroundStyle(.red)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Leave-by

private struct LeaveBanner: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaceResolver.self) private var places
    let now: Date

    var body: some View {
        let upcoming = (store.today?.schedule ?? [])
            .filter { $0.leaveBy != nil && ($0.start.map { $0 > now } ?? true) }
            .filter { $0.leaveBy!.timeIntervalSince(now) < 90 * 60 && now.timeIntervalSince($0.leaveBy!) < 15 * 60 }
            .sorted { $0.leaveBy! < $1.leaveBy! }
        if let ev = upcoming.first, let at = ev.leaveBy {
            let late = at < now
            let color: Color = late ? .red : at.timeIntervalSince(now) < 15 * 60 ? .orange : .blue
            HStack(spacing: 12) {
                Image(systemName: "figure.walk").font(.title3).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(late ? "Leave now for \(ev.title)" : "Leave by \(Fmt.time(at)) for \(ev.title)").font(.subheadline.weight(.semibold))
                    Text(late ? "\(Fmt.span(now.timeIntervalSince(at))) late" : "in \(Fmt.span(at.timeIntervalSince(now)))")
                        .font(.caption.monospacedDigit()).foregroundStyle(color)
                }
                Spacer()
                DirectionsButton(destination: places.destination(for: ev))
            }
            .padding(14)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            #if os(iOS)
            .contextMenu {
                Button { store.startActivity { try LiveActivities.startLeave(scheduleItem(ev)) } } label: {
                    Label("Countdown on Lock Screen", systemImage: "timer")
                }
            }
            #endif
        }
    }
}

/// Bridges the app's event model to the shared one used by Live Activities.
func scheduleItem(_ e: EventItem) -> ScheduleItem {
    ScheduleItem(title: e.title, start: e.start, end: e.end, allDay: e.allDay, location: e.location, leaveBy: e.leaveBy, category: e.category)
}

// MARK: - Get me home

struct RideCard: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if let r = store.activeRide {
            HStack(spacing: 12) {
                Image(systemName: "house").foregroundStyle(.green)
                    .font(.system(size: 18, weight: .regular)).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.label + (r.status == "pending" ? " · \(Fmt.time(r.createdAt))" : "")).font(.headline)
                    Text(r.note ?? (r.open ? "Your agent will update you here." : "Updated \(Fmt.ago(r.updatedAt))"))
                        .font(.caption).foregroundStyle(.secondary)
                    if r.open && r.sharedPickup {
                        Label("Your location was shared", systemImage: "location.fill").font(.caption2).foregroundStyle(.green)
                    }
                    if let home = store.settings?.home {
                        Button { Destination(name: "Home", coordinate: .init(latitude: home.lat, longitude: home.lon), address: home.address).open(.transit) } label: {
                            Label("Transit home instead", systemImage: "tram.fill").font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderless).padding(.top, 2)
                    }
                }
                Spacer()
                if r.open {
                    Button("Cancel") { Task { await store.cancelRide(r) } }.font(.subheadline)
                } else {
                    Button("Again") { store.confirmRide = true }.font(.subheadline)
                }
            }
            .padding(14)
            .paperCard()
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(r.status == "failed" ? Color.red.opacity(0.45) : Color.green.opacity(0.45), lineWidth: 1))
        } else {
            Button { store.confirmRide = true } label: {
                Label(store.busy ? "Sending…" : "Get me home", systemImage: "house")
                    .font(.system(.body, design: Theme.design).weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .foregroundStyle(.primary)
                    .paperCard()
            }
            .disabled(store.busy)
        }
    }
}

// MARK: - Live now (your agent's Live Activities)

private struct LiveNowSection: View {
    @Environment(AppStore.self) private var store
    let now: Date

    var body: some View {
        let items = store.agentActivities.filter { $0.endAt.map { $0 > now } ?? true }
        if !items.isEmpty {
            #if os(iOS)
            SectionHeader(title: "Live now", symbol: "light.beacon.max", trailing: AnyView(
                Button { store.showingLiveStudio = true } label: { Image(systemName: "plus").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.pencil) }
                    .buttonStyle(.plain).accessibilityLabel("New Live Activity")
            ))
            ForEach(items) { a in LiveCardRow(activity: a) }
            #else
            SectionHeader(title: "Live now", symbol: "light.beacon.max")
            ForEach(items) { a in AgentActivityCard(activity: a, now: now) }
            #endif
        }
    }
}

private struct AgentActivityCard: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let activity: AgentLiveActivity
    let now: Date

    var body: some View {
        let a = activity
        let tint = agentColor(a.color) ?? theme.accentColor
        // A yellow or very light glyph is unreadable on a light card, so draw it in the text colour.
        let lightTint = a.color == "yellow" || (agentColorLuminance(a.color) ?? 0) > 0.5
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Platform.symbolName(a.symbol)).font(.system(size: 16, weight: .regular))
                .foregroundStyle(lightTint ? Color.primary : tint)
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(a.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    AgentLiveValue(activity: a, tint: tint, now: now).font(.subheadline.weight(.semibold))
                }
                if let sub = a.subtitle { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if a.style == "progress", let p = a.progress { ProgressView(value: p).tint(tint).padding(.top, 2) }
                if let note = a.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Button { Task { await store.dismissAgentActivity(a) } } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold))
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .accessibilityLabel("Remove")
        }
        .padding(14)
        .paperCard()

        .contentShape(Rectangle())
        .onTapGesture { if let link = a.link { Platform.open(link) } }
        .accessibilityAction(named: "Remove") { Task { await store.dismissAgentActivity(a) } }
    }
}

/// The live part: a ticking countdown or timer, a percent, or the status.
struct AgentLiveValue: View {
    let activity: AgentLiveActivity
    let tint: Color
    /// From the TimelineView, so the card re-renders (and flips to the status) after the target.
    let now: Date

    var body: some View {
        let a = activity
        switch a.style {
        case "countdown":
            if let target = a.targetAt, target > now {
                Text(timerInterval: now...target, countsDown: true, showsHours: true).monospacedDigit().lineLimit(1)
            } else {
                Text(a.status ?? "Now").lineLimit(1)
            }
        case "timer":
            let start = a.startedAt ?? a.updatedAt
            // Well past any real end (see AgentValue in LiveActivityWidget), so it never freezes early.
            Text(timerInterval: start...start.addingTimeInterval(24 * 3600), countsDown: false, showsHours: true).monospacedDigit().lineLimit(1)
        case "progress":
            Text(a.shortValue(now: now) ?? "").monospacedDigit()
        default:
            if let s = a.status { Text(s).fontWeight(.bold).lineLimit(1) }
        }
    }
}

// MARK: - Briefing

/// A round icon button for the Today header (Notebook keeps the bare pencil-grey icon).
private struct HeaderIcon: View {
    let symbol: String
    let label: String
    var dot = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Theme.notebookStyle ? 19 : 15, weight: Theme.notebookStyle ? .regular : .semibold))
                .foregroundStyle(Theme.notebookStyle ? Color.pencil : Color.primary)
                .frame(width: Theme.notebookStyle ? 26 : 34, height: Theme.notebookStyle ? 26 : 34)
                .background { if !Theme.notebookStyle { Circle().fill(Color.cardBackground).overlay(Circle().strokeBorder(Color.rule, lineWidth: 0.5)) } }
                .overlay(alignment: .topTrailing) {
                    if dot { Circle().fill(.orange).frame(width: 9, height: 9).offset(x: 1, y: -1) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label + (dot ? ", something needs your answer" : ""))
    }
}

private struct Briefing: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let t = store.today
        BriefingCardBody(title: t == nil ? "Syncing…" : t?.headline ?? "Your agent hasn't sent today's briefing yet.",
                         summary: t?.summary, updated: t?.updatedAt.map { "Updated \(Fmt.ago($0))" })
    }
}

// MARK: - Quick capture

private struct QuickCapture: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    /// 0 to-do, 1 note, 2 tell me when.
    @State private var mode = 0
    private var asNote: Bool { mode == 1 }
    private var tellMe: Bool { mode == 2 }
    @State private var pickDue = false
    @State private var due = TodoDraft.defaultDue()
    @State private var keepWords = false
    /// True while a to-do, note or alert is being saved: a second Return waits instead of sending it twice.
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        let marked = asNote || tellMe ? (title: text, priority: nil) : SmartCapture.priority(text)
        let parsed = pickDue || keepWords || tellMe ? nil : SmartCapture.parse(marked.title)
        let title = parsed?.title ?? marked.title.trimmingCharacters(in: .whitespaces)
        Card(padding: 12) {
            HStack {
                TextField(tellMe ? "Tell me when… (e.g. Klavan replies)" : asNote ? "Jot a note for your agent…" : "Capture a to-do…", text: $text, axis: .vertical)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(submit)
                    .onChange(of: text) { keepWords = false }
                    .onChange(of: store.captureRequest) { consumeRequest() }
                    .onAppear { consumeRequest() }
                Button(action: submit) { Image(systemName: "plus.circle.fill").font(.title) }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Add")
            }
            // One line when it fits; otherwise the date control drops below the picker instead of widening the page.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { modePicker; dueControl; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 8) { modePicker; dueControl }
            }
            .padding(.top, 8)
            if parsed != nil || marked.priority != nil {
                HStack(spacing: 6) {
                    if let p = parsed {
                        HStack(spacing: 6) {
                            Label("\(Fmt.dueText(p.due))\(p.past ? " (already passed)" : "")", systemImage: "clock").font(.caption.weight(.semibold))
                            Button { keepWords = true } label: { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                                .accessibilityLabel("Keep the date words in the title")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(p.past ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                        .background(p.past ? AnyShapeStyle(Color.red.opacity(0.14)) : AnyShapeStyle(.tint.opacity(0.14)), in: Capsule())
                    }
                    if let level = marked.priority {
                        Label(level.label, systemImage: level == .low ? "arrow.down" : "exclamationmark")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .foregroundStyle(level.color)
                            .background(level.color.opacity(0.14), in: Capsule())
                    }
                }
                .padding(.top, 8)
            } else if tellMe && text.isEmpty {
                Text("Your agent watches for it and pings you when it happens.")
                    .font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
            } else if !asNote && !tellMe && text.isEmpty {
                if Theme.notebookStyle {
                Text("Tip: add a time (“tomorrow 5pm”) or “!” for high priority, “!!” for urgent.")
                    .font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
                }
            }
            if !asNote && !tellMe && title.count > 60 {
                Text("\(title.count)/60 — shorter titles read better on the Lock Screen.").font(.caption2).foregroundStyle(.orange).padding(.top, 6)
            }
            if tellMe { AlertsList() }
            let recent = store.notes.prefix(3)
            if !recent.isEmpty && !tellMe {
                Divider().padding(.vertical, 8)
                ForEach(recent) { n in
                    HStack(spacing: 8) {
                        Image(systemName: "note.text").foregroundStyle(.secondary)
                        Text(n.text).lineLimit(1)
                        Spacer()
                        Text(n.handled ? "Handled" : Fmt.ago(n.createdAt)).font(.caption).foregroundStyle(n.handled ? .green : .secondary)
                        Button { Task { await store.deleteNote(n) } } label: { Image(systemName: "xmark").font(.caption2) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Delete note")
                    }
                    .font(.subheadline).padding(.vertical, 2)
                }
            }
        }
    }

    private var modePicker: some View {
        Picker("Capture as", selection: $mode) {
            Text("To-do").tag(0)
            Text("Note").tag(1)
            Text("Tell me").tag(2)
        }
        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 240)
    }

    @ViewBuilder private var dueControl: some View {
        if tellMe {
            EmptyView()
        } else if pickDue {
            HStack(spacing: 8) {
                DatePicker("Due", selection: $due).labelsHidden().controlSize(.small)
                Button { pickDue = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            }
        } else {
            Button { pickDue = true } label: { Label("Due date", systemImage: "clock") }.font(.subheadline)
        }
    }

    private func consumeRequest() {
        guard let r = store.captureRequest else { return }
        mode = r.asNote ? 1 : 0
        // Let the scroll finish before the keyboard comes up.
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            focused = true
            store.captureRequest = nil
        }
    }

    private func submit() {
        let raw = text
        guard !raw.trimmingCharacters(in: .whitespaces).isEmpty, !sending else { return }
        let dueDate: Date? = pickDue ? due : nil
        let noteMode = asNote
        let detect = !keepWords
        // Only a successful save clears the box: a failed one keeps what was typed.
        sending = true
        if tellMe {
            Task {
                defer { sending = false }
                if await store.addAlert(raw.trimmingCharacters(in: .whitespacesAndNewlines)) { text = "" }
            }
            focused = false
            return
        }
        focused = false
        Task {
            defer { sending = false }
            if await store.capture(raw, asNote: noteMode, due: dueDate, detectDate: detect) {
                text = ""
                pickDue = false
                keepWords = false
            }
        }
    }
}

// MARK: - Schedule

private struct ScheduleSection: View {
    @Environment(AppStore.self) private var store
    let now: Date
    var body: some View {
        let items = store.today?.schedule ?? []
        if !items.isEmpty {
            SectionHeader(title: "Schedule", symbol: "calendar")
            Card(padding: 4) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, ev in
                    if i > 0 { Divider().padding(.leading, 96) }
                    ScheduleRow(event: ev, now: now)
                }
            }
        }
    }
}

struct ScheduleRow: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaceResolver.self) private var places
    let event: EventItem
    let now: Date

    var body: some View {
        let happening = event.isHappening(now)
        let past = event.isPast(now)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                if event.allDay { Text("All day").font(.caption.weight(.semibold)) }
                else if event.dateOnly { Text("Due today").font(.caption.weight(.semibold)) }
                else if let s = event.start {
                    Text(Fmt.time(s)).font(.subheadline.weight(.semibold))
                    // A guessed end is marked as one, never shown like a confirmed time.
                    if let e = event.end { Text((event.endIsPlaceholder ? "~" : "") + Fmt.time(e)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).frame(width: 74, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2).fill(happening ? Color.green : event.kind.color).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(event.title).font(.subheadline.weight(.semibold))
                    if happening { Text("NOW").font(.caption2.weight(.heavy)).foregroundStyle(.green).padding(.horizontal, 6).padding(.vertical, 1).background(Color.green.opacity(0.18), in: Capsule()) }
                    if let k = event.kindLabel { Text(k).font(.caption2.weight(.bold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 1).background(event.kind.color, in: Capsule()) }
                }
                if let loc = event.location {
                    let dest = places.destination(for: event)
                    HStack(spacing: 4) {
                        Image(systemName: "mappin.and.ellipse")
                        Text(loc)
                        if let d = Distance.fromYou(dest.coordinate, store.location.last) { Text("· \(d)") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if !past { DirectionsButton(destination: dest).padding(.top, 2) }
                }
                if let leave = event.leaveBy, !past, !happening {
                    Label("Leave by \(Fmt.time(leave)) · \(leave > now ? "in \(Fmt.span(leave.timeIntervalSince(now)))" : "\(Fmt.span(now.timeIntervalSince(leave))) ago")", systemImage: "figure.walk")
                        .font(.caption.weight(.medium)).foregroundStyle(leave < now ? .red : leave.timeIntervalSince(now) < 1800 ? .orange : .secondary)
                }
                if event.kind == .gig, let s = event.start, s > now {
                    Label("starts in \(Fmt.span(s.timeIntervalSince(now)))", systemImage: "clock").font(.caption).foregroundStyle(.purple)
                }
                if let t = event.travelMinutes, !past {
                    Text("\(t) min travel" + (event.bufferMinutes.map { " + \($0) min buffer" } ?? ""))
                        .font(.caption2).foregroundStyle(.secondary)
                } else if let b = event.bufferMinutes, !past {
                    Text("\(b) min buffer (travel not measured)").font(.caption2).foregroundStyle(.secondary)
                }
                if let n = event.notes { Text(n).font(.caption).foregroundStyle(.secondary) }
                if event.conflict != nil {
                    Button { store.editingEvent = event } label: {
                        Label("Changed in two places, tap to choose", systemImage: "arrow.triangle.branch")
                            .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10).padding(.horizontal, 10)
        .opacity(past && event.conflict == nil ? 0.45 : 1)
        .contentShape(Rectangle())
        .contextMenu {
            if event.itemId != nil { Button("Edit", systemImage: "pencil") { store.editingEvent = event } }
        }
    }
}

// MARK: - Due today, wins

private struct DueTodaySection: View {
    @Environment(AppStore.self) private var store
    let now: Date
    var body: some View {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        let due = store.todos.filter { !$0.done && !$0.isSnoozed(now) && ($0.dueAt.map { $0 < end } ?? false) }.sorted { $0.dueAt! < $1.dueAt! }
        if !due.isEmpty {
            let overdue = due.filter { $0.isOverdue(now) && !$0.isLocal }.count
            SectionHeader(title: "Due today", symbol: "checklist",
                          trailing: overdue > 0 ? AnyView(Button("Move \(overdue) overdue to tomorrow") { Task { await store.moveOverdueToTomorrow() } }.font(.subheadline)) : nil)
            Card(padding: 4) {
                ForEach(Array(due.prefix(6).enumerated()), id: \.element.id) { i, t in
                    if i > 0 { Divider().padding(.leading, 48) }
                    TodoRow(todo: t, now: now) { if !t.isLocal { store.editing = TodoDraft(t) } }.padding(.horizontal, 10)
                }
                if due.count > 6 {
                    Button("See all \(due.count)") { store.tab = .deadlines }.font(.subheadline).padding(10)
                }
            }
        }
    }
}

private struct WinsCard: View {
    @Environment(AppStore.self) private var store
    let now: Date
    var body: some View {
        var cal = Calendar.current
        let _ = (cal.firstWeekday = 2)
        let monday = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let hit = store.todos.filter { t in
            guard t.done, let c = t.completedAt, let d = t.dueAt else { return false }
            return c >= monday && c <= d
        }
        if !hit.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "trophy").font(.system(size: 18, weight: .regular)).foregroundStyle(.green).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(hit.count) deadline\(hit.count == 1 ? "" : "s") hit this week").font(.subheadline.weight(.semibold))
                    Text(hit.prefix(3).map(\.title).joined(separator: " · ") + (hit.count > 3 ? " +\(hit.count - 3) more" : ""))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
        }
    }
}

// MARK: - Updates

private struct UpdatesSection: View {
    @Environment(AppStore.self) private var store
    let now: Date
    var body: some View {
        let updates = (store.today?.updates ?? []).filter { !$0.dismissed && ($0.expiresAt.map { $0 > now } ?? true) }
        let unread = updates.filter { !$0.read }.count
        SectionHeader(title: "Live updates", symbol: "dot.radiowaves.left.and.right",
                      trailing: unread > 1 ? AnyView(Button("Mark all read") { Task { await store.markAllRead() } }.font(.subheadline)) : nil)
        if updates.isEmpty {
            Text("Nothing new. Your agent will post here when there's something you need to know.").font(.callout).foregroundStyle(.secondary)
        } else {
            ForEach(updates) { u in UpdateCard(update: u, now: now) }
            Text("Swipe left to dismiss · long-press for more").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
    }
}

private struct UpdateCard: View {
    @Environment(AppStore.self) private var store
    let update: UpdateItem
    let now: Date
    @State private var open = false
    @State private var dx: CGFloat = 0

    var body: some View {
        let u = update
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: u.symbol).font(.system(size: 16, weight: .regular))
                .foregroundStyle(u.level == .urgent ? AnyShapeStyle(.red) : u.level == .high ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(u.title).font(.subheadline.weight(u.read ? .regular : .semibold))
                    Spacer(minLength: 6)
                    Text(Fmt.ago(u.createdAt, now: now)).font(.caption).foregroundStyle(.secondary)
                }
                if u.level == .urgent || u.level == .high {
                    Text(u.level.label.uppercased()).font(.system(size: 10, weight: .semibold, design: Theme.design)).tracking(1).foregroundStyle(u.level.color)
                }
                if let b = u.body { Text(b).font(.callout).foregroundStyle(.secondary).lineLimit(open ? nil : 3) }
                if open {
                    HStack(spacing: 14) {
                        if let url = u.url { Link(destination: url) { Label("Open link", systemImage: "arrow.up.right.square") } }
                        Button(u.read ? "Mark unread" : "Mark read") { Task { await store.updateAction(u, u.read ? "unread" : "read") } }
                        Button("Dismiss", role: .destructive) { Task { await store.updateAction(u, "dismiss") } }
                    }
                    .font(.subheadline).padding(.top, 4)
                    if let e = u.expiresAt { Text("Disappears \(Fmt.ago(e, now: now))").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if !u.read { Circle().fill(.tint).frame(width: 8, height: 8).padding(.top, 6).accessibilityLabel("Unread") }
        }
        .padding(14)
        .paperCard()
        .overlay { if u.level == .urgent && !u.read { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.35), lineWidth: 1) } }
        .offset(x: dx)
        .opacity(1 + Double(dx) / 400)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy) { open.toggle() }
            if !u.read { Task { await store.updateAction(u, "read") } }
        }
        .gesture(DragGesture(minimumDistance: 20).onChanged { v in
            if abs(v.translation.width) > abs(v.translation.height) { dx = min(0, v.translation.width) }
        }.onEnded { v in
            if v.translation.width < -110 {
                withAnimation(.easeIn(duration: 0.15)) { dx = -500 }
                Task { await store.updateAction(u, "dismiss") }
            } else {
                withAnimation(.snappy) { dx = 0 }
            }
        })
        .contextMenu {
            Button(u.read ? "Mark unread" : "Mark read", systemImage: u.read ? "envelope.badge" : "envelope.open") { Task { await store.updateAction(u, u.read ? "unread" : "read") } }
            Button("Dismiss", systemImage: "xmark", role: .destructive) { Task { await store.updateAction(u, "dismiss") } }
        }
        .accessibilityAction(named: "Dismiss") { Task { await store.updateAction(u, "dismiss") } }
    }
}

// MARK: - Focus mode

private struct FocusView: View {
    @Environment(AppStore.self) private var store
    let now: Date
    var body: some View {
        let next = store.todos.filter { !$0.done && $0.dueAt != nil && !$0.isSnoozed(now) }.min { $0.dueAt! < $1.dueAt! }
        if let t = next, let due = t.dueAt {
            let over = due < now
            VStack(alignment: .leading, spacing: 8) {
                Text(Fmt.countdown(due, now: now)).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(over ? .red : .orange)
                Text(t.title).font(.title2.bold())
                Label(Fmt.dueText(due, now: now), systemImage: "clock").font(.subheadline).foregroundStyle(.secondary)
                Button { Task { await store.toggle(t) } } label: {
                    Label("Done", systemImage: "checkmark").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).padding(.top, 8)
            }
            .padding(20)
            .paperCard().overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(over ? Color.red.opacity(0.07) : .clear).allowsHitTesting(false))
            .overlay { if over { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.35), lineWidth: 1) } }
        } else {
            ContentUnavailableView("Nothing due", systemImage: "checkmark.circle", description: Text("Enjoy the breathing room."))
        }
        let rest = (store.today?.schedule ?? []).filter { $0.allDay || !($0.effectiveEnd.map { $0 < now } ?? false) }
        SectionHeader(title: "Rest of today", symbol: "calendar")
        if rest.isEmpty { Text("Nothing else on the schedule today.").foregroundStyle(.secondary) }
        else {
            Card(padding: 4) {
                ForEach(Array(rest.enumerated()), id: \.element.id) { i, ev in
                    if i > 0 { Divider().padding(.leading, 96) }
                    ScheduleRow(event: ev, now: now)
                }
            }
        }
    }
}


// MARK: - Calm Today

/// The one thing that matters right now: a ride on its way, time to leave, what's happening, what's next,
/// or the next deadline. Big and quiet, with a single action.
private struct NowCard: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaceResolver.self) private var places
    @Environment(ThemeStore.self) private var theme
    let now: Date

    private enum Moment {
        case leave(EventItem, Date), happening(EventItem), next(EventItem), due(TodoItem), clear(Int)
    }

    private var moment: Moment {
        let events = store.today?.schedule ?? []
        if let ev = events.filter({ e in e.leaveBy.map { $0.timeIntervalSince(now) < 90 * 60 && now.timeIntervalSince($0) < 15 * 60 } ?? false })
            .filter({ $0.start.map { $0 > now } ?? true }).min(by: { $0.leaveBy! < $1.leaveBy! }), let at = ev.leaveBy { return .leave(ev, at) }
        if let ev = events.first(where: { $0.isHappening(now) }) { return .happening(ev) }
        if let ev = events.filter({ !$0.allDay && ($0.start.map { $0 > now } ?? false) }).min(by: { $0.start! < $1.start! }) { return .next(ev) }
        if let t = store.todos.filter({ !$0.done && !$0.isSnoozed(now) && $0.dueAt != nil }).min(by: { $0.dueAt! < $1.dueAt! }) { return .due(t) }
        return .clear(store.todos.filter { !$0.done }.count)
    }

    var body: some View {
        if store.activeRide != nil {
            RideCard()
        } else {
            card
        }
    }

    @ViewBuilder private var card: some View {
        switch moment {
        case .leave(let ev, let at):
            let late = at < now
            hero(kicker: late ? "Leave now" : "Leave by \(Fmt.time(at))",
                 big: late ? "\(Fmt.span(now.timeIntervalSince(at))) late" : Fmt.span(at.timeIntervalSince(now)),
                 title: ev.title, detail: ev.location, tint: late ? .red : at.timeIntervalSince(now) < 15 * 60 ? .orange : theme.accentColor,
                 progress: 1 - min(max(at.timeIntervalSince(now) / (90 * 60), 0), 1)) {
                DirectionsButton(destination: places.destination(for: ev))
            }
        case .happening(let ev):
            let end = ev.effectiveEnd ?? now
            let total = max(end.timeIntervalSince(ev.start ?? now), 60)
            hero(kicker: "Happening now", big: "\(Fmt.span(max(end.timeIntervalSince(now), 0))) left", title: ev.title, detail: ev.location,
                 tint: .green, progress: 1 - end.timeIntervalSince(now) / total) { EmptyView() }
        case .next(let ev):
            hero(kicker: "Next · \(Fmt.time(ev.start!))", big: "in \(Fmt.span(ev.start!.timeIntervalSince(now)))", title: ev.title, detail: ev.location,
                 tint: theme.accentColor, progress: nil) {
                if ev.location != nil { DirectionsButton(destination: places.destination(for: ev)) }
            }
        case .due(let t):
            let overdue = t.isOverdue(now)
            hero(kicker: overdue ? "Overdue" : "Next deadline", big: Fmt.countdown(t.dueAt!, now: now), title: t.title,
                 detail: Fmt.dueText(t.dueAt!, now: now), tint: overdue ? .red : theme.accentColor, progress: nil) {
                Button { Task { await store.toggle(t) } } label: {
                    Label("Done", systemImage: "checkmark").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.fieldBackground, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        case .clear(let open):
            hero(kicker: "All clear", big: open == 0 ? "Nothing due" : "\(open) open", title: open == 0 ? "Enjoy the quiet." : "None with a deadline coming up.",
                 detail: nil, tint: .green, progress: nil) { EmptyView() }
        }
    }

    private func hero<A: View>(kicker: String, big: String, title: String, detail: String?, tint: Color, progress: Double?,
                               @ViewBuilder action: () -> A) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(kicker.uppercased()).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(tint)
            Text(big)
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .tracking(-1)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(2)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.pencil).lineLimit(1) }
                }
                Spacer(minLength: 8)
                action()
            }
            if let progress {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.fieldBackground)
                        Capsule().fill(tint).frame(width: max(6, g.size.width * min(max(progress, 0), 1)))
                    }
                }
                .frame(height: 5)
                .padding(.top, 4)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard(radius: 18)
    }
}

/// Everything waiting, as one row of chips. Each opens its list, so Today stays short.
private struct AttentionChips: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let now: Date
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable { case asks, updates; var id: String { rawValue } }

    var body: some View {
        let asks = store.pendingAsks.count
        let overdue = store.overdue.count
        let projects = store.projects.filter { $0.shown == .needsYou }.count
        let unread = (store.today?.updates ?? []).filter { !$0.read && !$0.dismissed && ($0.expiresAt.map { $0 > now } ?? true) }.count
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if asks > 0 { chip("\(asks) waiting on you", "hand.raised.fill", .orange) { sheet = .asks } }
                if overdue > 0 { chip("\(overdue) overdue", "exclamationmark.circle.fill", .red) { store.tab = .deadlines } }
                if projects > 0 { chip("\(projects) project\(projects == 1 ? "" : "s") need you", "folder.fill", .orange) {
                    store.activitySection = .projects; store.showingActivity = true
                } }
                if theme.showUpdates { chip(unread > 0 ? "\(unread) new update\(unread == 1 ? "" : "s")" : "Updates", "bell.fill", unread > 0 ? theme.accentColor : Color.pencil) { sheet = .updates } }
                chip(store.busy ? "Sending…" : "Get me home", "house.fill", Color.pencil) { store.confirmRide = true }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 2)
        }
        .scrollClipDisabled()
        .sheet(item: $sheet) { s in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch s {
                        case .asks: WaitingOnYouSection()
                        case .updates: UpdatesSection(now: now)
                        }
                    }
                    .padding()
                }
                .background(Color.groupedBackground.ignoresSafeArea())
                .navigationTitle(s == .asks ? "Waiting on you" : "Updates")
                .inlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } } }
            }
            .sheetSize()
        }
    }

    private func chip(_ text: String, _ symbol: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(tint)
                Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.cardBackground, in: Capsule())
            .shadow(color: .black.opacity(0.04), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }
}

/// Today's events and deadlines on one line through the day, with a marker for now.
private struct DayTimeline: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let now: Date

    private enum Item: Identifiable {
        case event(EventItem), todo(TodoItem)
        var id: String { switch self { case .event(let e): "e" + e.id; case .todo(let t): "t" + t.id } }
        var time: Date? { switch self { case .event(let e): e.allDay || e.dateOnly ? nil : e.start; case .todo(let t): t.dueTimeUnknown ? nil : t.dueAt } }
    }

    var body: some View {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        let events = (store.today?.schedule ?? []).map(Item.event)
        let todos = store.todos.filter { !$0.done && !$0.isSnoozed(now) && ($0.dueAt.map { $0 < end } ?? false) }.map(Item.todo)
        let items = (events + todos).sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
        if !items.isEmpty {
            let overdue = store.overdue.count
            SectionHeader(title: "Today", symbol: "calendar",
                          trailing: overdue > 0 ? AnyView(Button("Move overdue to tomorrow") { Task { await store.moveOverdueToTomorrow() } }.font(.footnote)) : nil)
            VStack(alignment: .leading, spacing: 0) {
                let nowIndex = items.firstIndex { ($0.time ?? .distantPast) > now } ?? items.count
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    if i == nowIndex && i > 0 { nowMarker }
                    row(item, last: i == items.count - 1)
                }
                if nowIndex == items.count && !items.isEmpty { nowMarker }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 14)
            .paperCard(radius: 18)
        }
    }

    private var nowMarker: some View {
        HStack(spacing: 8) {
            Text(Fmt.time(now)).font(.caption2.weight(.bold)).monospacedDigit().foregroundStyle(theme.accentColor).frame(width: 58, alignment: .trailing)
            Circle().fill(theme.accentColor).frame(width: 7, height: 7)
            Rectangle().fill(theme.accentColor.opacity(0.5)).frame(height: 1)
        }
        .padding(.vertical, 4)
        .accessibilityLabel("Now, \(Fmt.time(now))")
    }

    @ViewBuilder private func row(_ item: Item, last: Bool) -> some View {
        switch item {
        case .event(let e):
            let past = e.isPast(now)
            line(time: e.allDay ? "All day" : e.dateOnly ? "Today" : e.start.map(Fmt.time) ?? "", dot: e.isHappening(now) ? .green : e.kind.color, last: last) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).font(.subheadline.weight(.semibold))
                    if let l = e.location { Text(l).font(.caption).foregroundStyle(Color.pencil).lineLimit(1) }
                    if e.conflict != nil { Label("Changed in two places", systemImage: "arrow.triangle.branch").font(.caption2.weight(.semibold)).foregroundStyle(.orange) }
                }
            }
            .opacity(past ? 0.4 : 1)
            .contentShape(Rectangle())
            .onTapGesture { if e.itemId != nil { store.editingEvent = e } }
        case .todo(let t):
            line(time: t.dueTimeUnknown ? "Today" : t.dueAt.map { Calendar.current.isDate($0, inSameDayAs: now) ? Fmt.time($0) : $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "", dot: t.isOverdue(now) ? .red : Color.pencil, hollow: true, last: last) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.subheadline.weight(.medium))
                        Text(t.isOverdue(now) ? "Overdue" : t.assignment?.course ?? "Due").font(.caption).foregroundStyle(t.isOverdue(now) ? .red : Color.pencil)
                    }
                    Spacer()
                    Button { Task { await store.toggle(t) } } label: {
                        Image(systemName: "circle").font(.title3).foregroundStyle(Color.pencil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mark \(t.title) done")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if !t.isLocal { store.editing = TodoDraft(t) } }
        }
    }

    private func line<C: View>(time: String, dot: Color, hollow: Bool = false, last: Bool, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(time).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Color.pencil)
                .frame(width: 58, alignment: .trailing).padding(.top, 2)
            VStack(spacing: 0) {
                Circle().strokeBorder(dot, lineWidth: hollow ? 2 : 0).background(Circle().fill(hollow ? Color.clear : dot)).frame(width: 9, height: 9).padding(.top, 5)
                if !last { Rectangle().fill(Color.rule).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            .frame(width: 9)
            content().padding(.bottom, last ? 0 : 14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
