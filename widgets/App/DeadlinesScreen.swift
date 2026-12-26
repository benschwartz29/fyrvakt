import SwiftUI

struct TodoRow: View {
    @Environment(AppStore.self) private var store
    let todo: TodoItem
    let now: Date
    var onTap: (() -> Void)?

    var body: some View {
        let t = todo
        HStack(alignment: .top, spacing: 12) {
            Button { Task { await store.toggle(t) } } label: {
                Image(systemName: t.done ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(t.done ? Color.green : t.level == .urgent ? .red : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t.done ? "Mark not done" : "Mark done")
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.body.weight(.medium))
                    .strikethrough(t.done).foregroundStyle(t.done ? .secondary : .primary)
                HStack(spacing: 8) {
                    if let due = t.dueAt, t.noLateLabel || t.dueTimeUnknown {
                        // Only the date is known (no time is made up), or it's handed in and not confirmed: never "overdue".
                        Label(t.assignment?.completion == "submitted_unconfirmed" ? "Submitted, not confirmed"
                              : "\(due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · time not given", systemImage: "calendar")
                            .foregroundStyle(.secondary)
                    } else if let due = t.dueAt {
                        Label(t.done ? Fmt.dueText(due, now: now) : "\(Fmt.dueText(due, now: now)) · \(Fmt.countdown(due, now: now))", systemImage: "clock")
                            .foregroundStyle(Fmt.dueColor(t, now: now))
                            .monospacedDigit()
                    }
                    if let a = t.assignment { Text(a.course).foregroundStyle(.secondary) }
                    if t.level == .high || t.level == .urgent {
                        Text(t.level.label).fontWeight(.bold).foregroundStyle(t.level.color)
                    }
                    if t.isSnoozed(now), let s = t.snoozedUntil {
                        Label("until \(Fmt.dueText(s, now: now))", systemImage: "moon.zzz.fill").foregroundStyle(.indigo)
                    }
                    if t.fromAgent { Image(systemName: "light.beacon.max").foregroundStyle(.tint).accessibilityLabel("From your agent") }
                    if t.isLocal { Label("Waiting for connection", systemImage: "icloud.slash").foregroundStyle(.secondary) }
                }
                .font(.caption)
                if let n = t.notes, !t.done { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
    }
}

struct DeadlinesScreen: View {
    @Environment(AppStore.self) private var store
    @State private var filter: Filter = .open
    @State private var confirmMove = false
    @State private var planning = false
    @State private var search = ""

    enum Filter: String, CaseIterable, Identifiable { case open = "Open", today = "Today", snoozed = "Snoozed", done = "Done"; var id: Self { self } }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let now = ctx.date
                let groups = grouped(now)
                FyrList {
                    Section {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                    if let e = store.error { Section { ErrorBanner(text: e) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets()) }
                    if groups.isEmpty {
                        ContentUnavailableView(emptyTitle, systemImage: filter == .done ? "tray" : "checkmark.circle",
                                               description: Text(filter == .open ? "Tap + to add one, or let your agent add them." : ""))
                            .listRowBackground(Color.clear)
                    }
                    ForEach(groups, id: \.title) { g in
                        Section {
                            ForEach(g.items) { t in
                                TodoRow(todo: t, now: now) { edit(t) }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) { Task { await store.delete(t) } } label: { Label("Delete", systemImage: "trash") }
                                        if !t.done {
                                            Menu {
                                                snoozeOptions(t, now: now)
                                            } label: { Label("Snooze", systemImage: "moon.zzz") }
                                            .tint(.indigo)
                                        }
                                    }
                                    .swipeActions(edge: .leading) {
                                        Button { Task { await store.toggle(t) } } label: {
                                            Label(t.done ? "Undo" : "Done", systemImage: t.done ? "arrow.uturn.backward" : "checkmark")
                                        }
                                        .tint(.green)
                                    }
                                    .contextMenu {
                                        Button("Edit", systemImage: "pencil") { edit(t) }
                                        if !t.done {
                                            Menu("Snooze", systemImage: "moon.zzz") { snoozeOptions(t, now: now) }
                                            if t.isSnoozed(now) { Button("Unsnooze", systemImage: "sun.max") { Task { await store.snooze(t, until: nil) } } }
                                            #if os(iOS)
                                            if t.dueAt != nil {
                                                Button("Countdown on Lock Screen", systemImage: "timer") {
                                                    store.startActivity { try LiveActivities.startDeadline(Todo(id: t.id, title: t.title, notes: t.notes, dueAt: t.dueAt, priority: t.priority, source: t.source, done: t.done, snoozedUntil: t.snoozedUntil)) }
                                                }
                                            }
                                            #endif
                                        }
                                        Button("Delete", systemImage: "trash", role: .destructive) { Task { await store.delete(t) } }
                                    }
                            }
                        } header: {
                            HStack {
                                Text(g.title)
                                Spacer()
                                if g.title == "Overdue" && filter != .done {
                                    Button("Move to tomorrow") { confirmMove = true }
                                        .font(.caption.weight(.semibold)).textCase(nil).buttonStyle(.borderless)
                                }
                                Text("\(g.items.count)")
                            }
                            .foregroundStyle(g.title == "Overdue" ? .red : .secondary)
                        }
                    }
                }
                .searchable(text: $search, prompt: "Search to-dos")
                .paperList()
                .refreshable { await store.refresh() }
            }
            .navigationTitle("Deadlines")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { store.editing = TodoDraft() } label: { Label("New to-do", systemImage: "square.and.pencil") }
                        Button { planning = true } label: { Label("Plan from text or photo…", systemImage: "text.viewfinder") }
                    } label: { Image(systemName: "plus") } primaryAction: { store.editing = TodoDraft() }
                    .accessibilityLabel("New to-do")
                }
            }
            .onChange(of: store.planRequest, initial: true) { _, on in if on { store.planRequest = false; planning = true } }
            .sheet(isPresented: $planning) {
                PlanFromTextSheet()
            }
            .confirmationDialog("Move \(store.overdue.count) overdue to-do\(store.overdue.count == 1 ? "" : "s") to tomorrow?", isPresented: $confirmMove, titleVisibility: .visible) {
                Button("Move to tomorrow") { Task { await store.moveOverdueToTomorrow() } }
            } message: {
                Text("Each keeps its time of day. You can undo right after.")
            }
        }
    }

    private func edit(_ t: TodoItem) {
        if t.isLocal { store.show("This one syncs when you're back online, then you can edit it") } else { store.editing = TodoDraft(t) }
    }

    private var emptyTitle: String {
        switch filter {
        case .open: "All clear"
        case .today: "Nothing due today"
        case .snoozed: "Nothing snoozed"
        case .done: "Nothing finished yet"
        }
    }

    @ViewBuilder
    private func snoozeOptions(_ t: TodoItem, now: Date) -> some View {
        let cal = Calendar.current
        Button("1 hour") { Task { await store.snooze(t, until: now.addingTimeInterval(3600)) } }
        Button("3 hours") { Task { await store.snooze(t, until: now.addingTimeInterval(3 * 3600)) } }
        if cal.component(.hour, from: now) < 17 {
            Button("This evening") { Task { await store.snooze(t, until: cal.date(bySettingHour: 18, minute: 0, second: 0, of: now)!) } }
        }
        Button("Tomorrow morning") {
            Task { await store.snooze(t, until: cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: now)!)!) }
        }
    }

    private struct Group { let title: String; let items: [TodoItem] }

    private func grouped(_ now: Date) -> [Group] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var items = store.todos.filter { q.isEmpty || $0.title.lowercased().contains(q) || ($0.notes?.lowercased().contains(q) ?? false) }
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        switch filter {
        case .done:
            items = items.filter(\.done).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
            return items.isEmpty ? [] : [Group(title: "Finished", items: Array(items.prefix(100)))]
        case .snoozed:
            items = items.filter { !$0.done && $0.isSnoozed(now) }.sorted { $0.snoozedUntil! < $1.snoozedUntil! }
            return items.isEmpty ? [] : [Group(title: "Snoozed", items: items)]
        case .today:
            items = items.filter { !$0.done && !$0.isSnoozed(now) && ($0.dueAt.map { $0 < tomorrow } ?? false) }
        case .open:
            items = items.filter { !$0.done && !$0.isSnoozed(now) }
        }
        let rank: (TodoItem) -> Int = { [PriorityLevel.urgent: 0, .high: 1, .normal: 2, .low: 3][$0.level] ?? 2 }
        items.sort { a, b in
            switch (a.dueAt, b.dueAt) {
            case let (x?, y?): x != y ? x < y : rank(a) < rank(b)
            case (.some, nil): true
            case (nil, .some): false
            default: rank(a) != rank(b) ? rank(a) < rank(b) : a.title < b.title
            }
        }
        let weekEnd = cal.date(byAdding: .day, value: 7, to: cal.startOfDay(for: now))!
        let buckets: [(String, (TodoItem) -> Bool)] = [
            ("Overdue", { $0.dueAt.map { $0 < now } ?? false }),
            ("Today", { $0.dueAt.map { $0 >= now && $0 < tomorrow } ?? false }),
            ("Tomorrow", { $0.dueAt.map { $0 >= tomorrow && $0 < cal.date(byAdding: .day, value: 1, to: tomorrow)! } ?? false }),
            ("This week", { $0.dueAt.map { $0 >= cal.date(byAdding: .day, value: 1, to: tomorrow)! && $0 < weekEnd } ?? false }),
            ("Later", { $0.dueAt.map { $0 >= weekEnd } ?? false }),
            ("No deadline", { $0.dueAt == nil }),
        ]
        return buckets.compactMap { name, test in
            let g = items.filter(test)
            return g.isEmpty ? nil : Group(title: name, items: g)
        }
    }
}

struct TodoEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: TodoDraft
    @State private var saving = false
    @State private var confirmDelete = false
    @FocusState private var titleFocused: Bool
    private var timeUnknown: Bool { draft.todoId.flatMap { id in store.todos.first { $0.id == id } }?.dueTimeUnknown == true }

    var body: some View {
        NavigationStack {
            FyrForm {
                Section {
                    TextField("What needs doing?", text: $draft.title, axis: .vertical)
                        .font(.body.weight(.medium))
                        .focused($titleFocused)
                    TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(2...6)
                } footer: {
                    if draft.title.count > 60 {
                        Text("\(draft.title.count)/60 — shorter titles fit better on widgets and the Lock Screen.").foregroundStyle(.orange)
                    }
                }
                Section {
                    Toggle("Deadline", isOn: $draft.hasDeadline.animation())
                    if draft.hasDeadline {
                        if timeUnknown {
                            // Only the date was given: don't show (or invent) a time.
                            DatePicker("Due", selection: $draft.due, displayedComponents: .date)
                            Text("No time was given for this one.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            DatePicker("Due", selection: $draft.due)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                quick("In 1 hour", Date.now.addingTimeInterval(3600))
                                quick("Tonight", Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: .now)!)
                                quick("Tomorrow 9 AM", Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Calendar.current.date(byAdding: .day, value: 1, to: .now)!)!)
                                quick("Next week", Calendar.current.date(byAdding: .day, value: 7, to: draft.due)!)
                            }
                        }
                        if draft.fromAgent, let orig = draft.dueOriginal, abs(orig.timeIntervalSince(draft.due)) > 59 {
                            Label("Your agent set this deadline (\(Fmt.dueText(orig))). Changing it here is fine — your agent sees the new time.", systemImage: "light.beacon.max")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Priority") {
                    Picker("Priority", selection: $draft.priority) {
                        ForEach(PriorityLevel.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                if let id = draft.todoId, store.todos.first(where: { $0.id == id })?.assignment != nil {
                    AssignmentSection(todoId: id)
                }
                if let id = draft.todoId, let t = store.todos.first(where: { $0.id == id }) {
                    Section {
                        if t.isSnoozed(), let s = t.snoozedUntil {
                            Button("Unsnooze (snoozed until \(Fmt.dueText(s)))") { Task { await store.snooze(t, until: nil); dismiss() } }
                        }
                        Button(t.done ? "Mark not done" : "Mark done") { Task { await store.toggle(t); dismiss() } }
                        Button("Delete", role: .destructive) { confirmDelete = true }
                    } footer: {
                        if t.fromAgent { Text("Added by your agent.") }
                    }
                }
            }
            .groupedForm()
            .navigationTitle(draft.todoId == nil ? "New to-do" : "Edit to-do")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        saving = true
                        Task {
                            if await store.save(draft) { dismiss() }
                            saving = false
                        }
                    }
                    .disabled(saving || draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Delete this to-do?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let id = draft.todoId, let t = store.todos.first(where: { $0.id == id }) { Task { await store.delete(t) } }
                    dismiss()
                }
            }
            .onAppear { if draft.todoId == nil { titleFocused = true } }
        }
        .sheetSize()
    }

    private func quick(_ label: String, _ date: Date) -> some View {
        Button(label) { draft.due = date }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
    }
}
