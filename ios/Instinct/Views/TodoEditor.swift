import SwiftUI

struct TodoEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TodoDraft
    @State private var saving = false
    @State private var error: String?
    @FocusState private var titleFocused: Bool

    init(draft: TodoDraft) {
        _draft = State(initialValue: draft)
    }

    private var isNew: Bool { draft.todoId == nil }
    private var canSave: Bool { !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !saving }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What needs doing?", text: $draft.title, axis: .vertical)
                        .font(.headline)
                        .focused($titleFocused)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(2...8)
                } footer: {
                    if draft.fromAgent { Label("Added by Instinct", systemImage: "sparkles") }
                }

                Section("Deadline") {
                    Toggle("Has a deadline", isOn: $draft.hasDeadline.animation())
                    if draft.hasDeadline {
                        DatePicker("Due", selection: $draft.dueAt)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                chip("Today 5 PM", hour: 17, daysAhead: 0)
                                chip("Tonight 9 PM", hour: 21, daysAhead: 0)
                                chip("Tomorrow 9 AM", hour: 9, daysAhead: 1)
                                chip("In a week", hour: 9, daysAhead: 7)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }

                Section("Priority") {
                    Picker("Priority", selection: $draft.priority) {
                        ForEach(Priority.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }

                if !isNew, let id = draft.todoId, let todo = model.todos.first(where: { $0.id == id }) {
                    Section {
                        Button("Delete To-Do", role: .destructive) {
                            Task {
                                await model.delete(todo)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New To-Do" : "Edit To-Do")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") { Task { await save() } }
                        .bold()
                        .disabled(!canSave)
                }
            }
            .onAppear { if isNew { titleFocused = true } }
        }
        .presentationDragIndicator(.visible)
    }

    private func chip(_ title: String, hour: Int, daysAhead: Int) -> some View {
        Button(title) {
            let cal = Calendar.current
            let day = cal.date(byAdding: .day, value: daysAhead, to: .now)!
            draft.dueAt = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .font(.footnote)
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await model.save(draft)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
