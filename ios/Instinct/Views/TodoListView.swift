import SwiftUI

struct TodoListView: View {
    @Environment(AppModel.self) private var model
    @State private var showDone = false
    @State private var editing: TodoDraft?
    @State private var quickTitle = ""
    @FocusState private var quickFocused: Bool

    private struct Group: Identifiable {
        let title: String
        let items: [Todo]
        var id: String { title }
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let groups = groups(now: context.date)
                List {
                    if !showDone {
                        Section {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                TextField("Add a to-do", text: $quickTitle)
                                    .focused($quickFocused)
                                    .submitLabel(.done)
                                    .onSubmit(addQuick)
                            }
                        }
                    }
                    ForEach(groups) { group in
                        Section(group.title) {
                            ForEach(group.items) { todo in
                                TodoRow(todo: todo, now: context.date)
                                    .contentShape(Rectangle())
                                    .onTapGesture { editing = TodoDraft(todo: todo) }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            Task { await model.delete(todo) }
                                        } label: { Label("Delete", systemImage: "trash") }
                                    }
                                    .swipeActions(edge: .leading) {
                                        Button {
                                            Task { await model.toggle(todo) }
                                        } label: {
                                            Label(todo.done ? "Reopen" : "Done", systemImage: todo.done ? "arrow.uturn.backward" : "checkmark")
                                        }
                                        .tint(todo.done ? .gray : .green)
                                    }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.immediately)
                .overlay {
                    if groups.isEmpty {
                        ContentUnavailableView(
                            showDone ? "Nothing completed yet" : "All clear",
                            systemImage: showDone ? "checkmark.circle" : "sparkles",
                            description: Text(showDone ? "Finished to-dos from the last week show up here." : "Add a to-do above, or Instinct will add them for you.")
                        )
                    }
                }
            }
            .navigationTitle("To-Do")
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $showDone) {
                        Text("Open").tag(false)
                        Text("Done").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = TodoDraft()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New to-do with deadline")
                }
            }
            .sheet(item: $editing) { draft in
                TodoEditor(draft: draft)
            }
        }
    }

    private func addQuick() {
        let title = quickTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        quickTitle = ""
        Task { await model.quickAdd(title) }
        quickFocused = true
    }

    private func groups(now: Date) -> [Group] {
        if showDone {
            let done = model.todos.filter(\.done).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
            return done.isEmpty ? [] : [Group(title: "Completed", items: done)]
        }
        let cal = Calendar.current
        let open = model.todos.filter { !$0.done }
        let startOfToday = cal.startOfDay(for: now)
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday)!
        let startOfDayAfter = cal.date(byAdding: .day, value: 2, to: startOfToday)!
        let inAWeek = cal.date(byAdding: .day, value: 7, to: startOfToday)!

        func bucket(_ title: String, _ match: (Date) -> Bool) -> Group {
            Group(title: title, items: open.filter { $0.dueAt.map(match) ?? false })
        }
        return [
            bucket("Overdue") { $0 < now },
            bucket("Today") { $0 >= now && $0 < startOfTomorrow },
            bucket("Tomorrow") { $0 >= startOfTomorrow && $0 < startOfDayAfter },
            bucket("This week") { $0 >= startOfDayAfter && $0 < inAWeek },
            bucket("Later") { $0 >= inAWeek },
            Group(title: "No deadline", items: open.filter { $0.dueAt == nil }),
        ].filter { !$0.items.isEmpty }
    }
}

struct TodoRow: View {
    @Environment(AppModel.self) private var model
    let todo: Todo
    var now: Date = .now

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button {
                Task { await model.toggle(todo) }
            } label: {
                Image(systemName: todo.done ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(todo.done ? Color.green : todo.priority == .urgent ? .red : Color(.tertiaryLabel))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.success, trigger: todo.done) { _, done in done }
            .accessibilityLabel(todo.done ? "Mark not done" : "Mark done")

            VStack(alignment: .leading, spacing: 4) {
                Text(todo.title)
                    .font(.body)
                    .strikethrough(todo.done)
                    .foregroundStyle(todo.done ? .secondary : .primary)
                HStack(spacing: 10) {
                    if let due = todo.dueAt {
                        Label(DueText.text(for: due, done: todo.done, now: now), systemImage: "clock")
                            .foregroundStyle(DueText.color(for: todo, now: now))
                    }
                    if todo.priority == .high || todo.priority == .urgent {
                        Label(todo.priority.label, systemImage: "flag.fill")
                            .foregroundStyle(todo.priority.color)
                    }
                    if todo.fromAgent {
                        Label("Instinct", systemImage: "sparkles")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption)
                .labelStyle(CompactLabelStyle())
                if let notes = todo.notes, !todo.done {
                    Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
