import SwiftUI

// MARK: - Assignment requirements (inside the to-do editor)

/// Shown when Instinct has saved requirements for this deadline: what's asked, where it came from,
/// when it was checked, and earlier versions marked as superseded.
struct AssignmentSection: View {
    @Environment(AppStore.self) private var store
    let todoId: String
    @State private var item: AssignmentItem?
    @State private var loaded = false
    @State private var loading = false
    @State private var showHistory = false

    var body: some View {
        Group {
            if let a = item {
                Section {
                    Text(a.requirements).font(.callout).textSelection(.enabled)
                    if let s = a.source, s.label != nil || s.url != nil || s.instructor != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            if let l = s.label {
                                if let u = s.url { Link(destination: u) { Label(l, systemImage: "doc.text.magnifyingglass") } } else { Label(l, systemImage: "doc.text") }
                            }
                            if let i = s.instructor { Label(i, systemImage: "person").foregroundStyle(.secondary) }
                        }
                        .font(.caption)
                    }
                    Label(a.verifiedAt.map { "Checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not checked against the source yet",
                          systemImage: a.verifiedAt == nil ? "questionmark.circle" : "checkmark.seal")
                        .font(.caption).foregroundStyle(a.verifiedAt == nil ? Color.orange : Color.secondary)
                    if a.dueTimeKnown == false {
                        Label("Only the due date is known, not the time.", systemImage: "calendar.badge.clock").font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Status", selection: Binding(get: { Completion(rawValue: a.completion) ?? .unknown }, set: { c in Task { await set(c) } })) {
                        ForEach(Completion.allCases) { Text($0.label).tag($0) }
                    }
                    let older = (a.revisions ?? []).filter(\.superseded)
                    if !older.isEmpty {
                        DisclosureGroup("Earlier guidance (\(older.count))", isExpanded: $showHistory) {
                            ForEach(older) { r in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("SUPERSEDED · v\(r.revision)").font(.caption2.weight(.bold)).foregroundStyle(.orange)
                                    Text(r.requirements).font(.caption).strikethrough(true, color: .secondary).foregroundStyle(.secondary)
                                    if let n = r.changeNote { Text(n).font(.caption2).foregroundStyle(.secondary) }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .font(.caption)
                    }
                } header: {
                    Text("Requirements · \(a.course)")
                } footer: {
                    Text("Version \(a.revision). Newer guidance replaces older; older versions stay here, marked superseded.")
                }
            } else if !loaded || loading {
                // A real row, so the load below runs (an empty view would never start it).
                Section("Requirements") { ProgressView() }
            }
        }
        .task(id: todoId) {
            guard !loaded, let creds = store.creds else { return }
            loading = true
            item = try? await AppAPI(creds: creds).assignment(todoId: todoId)
            loaded = true
            loading = false
        }
    }

    private func set(_ c: Completion) async {
        guard let creds = store.creds else { return }
        do {
            item = try await AppAPI(creds: creds).setCompletion(todoId: todoId, c)
            await store.refresh()
        } catch { store.show(error.localizedDescription) }
    }
}

// MARK: - Editing one schedule item

struct ScheduleItemEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let event: EventItem
    @State private var title = ""
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var hasEnd = false
    @State private var location = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            FyrForm {
                if let c = event.conflict {
                    Section {
                        Label(c.summary, systemImage: "arrow.triangle.branch").font(.callout)
                        Button("Keep mine") { Task { await resolve(keepMine: true) } }
                        Button(c.removedByAgent == true ? "Remove it" : "Use your agent's version") { Task { await resolve(keepMine: false) } }
                    } header: { Text("Changed in two places") } footer: {
                        Text("You edited this on your phone and your agent's calendar has something different. Nothing was replaced until you choose.")
                    }
                }
                Section {
                    TextField("Title", text: $title)
                    if !event.allDay && !event.dateOnly {
                        DatePicker("Starts", selection: $start)
                        Toggle("Confirmed end time", isOn: $hasEnd)
                        if hasEnd { DatePicker("Ends", selection: $end, in: start...) }
                    }
                    TextField("Location", text: $location)
                } footer: {
                    if event.endIsPlaceholder && !hasEnd { Text("The end time was a guess. Turn on \"Confirmed end time\" if you know it.") }
                }
                if event.travelMinutes != nil || event.bufferMinutes != nil {
                    Section("Getting there") {
                        if let t = event.travelMinutes { LabeledContent("Travel (measured)", value: "\(t) min") }
                        if let b = event.bufferMinutes { LabeledContent("Planning buffer", value: "\(b) min") }
                    }
                }
            }
            .groupedForm()
            .navigationTitle("Edit event")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                title = event.title
                start = event.start ?? .now
                hasEnd = event.end != nil && !event.endIsPlaceholder
                end = event.end ?? start.addingTimeInterval(3600)
                location = event.location ?? ""
            }
        }
        .sheetSize()
    }

    private func save() async {
        guard let id = event.itemId, let creds = store.creds else { return }
        saving = true
        defer { saving = false }
        var fields: [String: Any] = ["title": title, "location": location.isEmpty ? NSNull() : location]
        if !event.allDay && !event.dateOnly {
            fields["start"] = start.ISO8601Format()
            fields["end"] = hasEnd ? end.ISO8601Format() : (event.end.map { $0.ISO8601Format() } ?? NSNull())
            fields["end_is_placeholder"] = !hasEnd && event.end != nil
        }
        do {
            _ = try await AppAPI(creds: creds).editScheduleItem(id, revision: event.revision, fields)
            Platform.success()
            await store.refresh()
            dismiss()
        } catch WatchAPIError.server(let msg) where msg.contains("changed") {
            store.show("Your agent updated this while you were editing. Showing the latest. Try again.")
            await store.refresh()
            dismiss()
        } catch { store.show(error.localizedDescription) }
    }

    private func resolve(keepMine: Bool) async {
        guard let id = event.itemId, let creds = store.creds else { return }
        do {
            _ = try await AppAPI(creds: creds).resolveConflict(id, keepMine: keepMine)
            await store.refresh()
            dismiss()
        } catch { store.show(error.localizedDescription) }
    }
}

// MARK: - Planning preferences

struct PreferencesScreen: View {
    @Environment(AppStore.self) private var store
    @State private var data: PreferencesData?
    @State private var adding: PreferenceCategory?
    @State private var editing: PreferenceItem?
    @State private var error: String?

    private let permissionRows: [(key: String, label: String, symbol: String)] = [
        ("send", "Send messages or email", "paperplane"),
        ("share", "Share your info", "square.and.arrow.up"),
        ("book", "Book or reserve", "calendar.badge.plus"),
        ("spend", "Spend money", "creditcard"),
    ]

    var body: some View {
        FyrForm {
            if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
            let suggested = data?.preferences.filter { !$0.confirmed } ?? []
            if !suggested.isEmpty {
                Section {
                    ForEach(suggested) { p in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(p.label.replacingOccurrences(of: " (suggested)", with: "")).font(.subheadline.weight(.semibold))
                            Text(p.value).font(.subheadline)
                            HStack {
                                Button("Confirm") { Task { await run { try await $0.confirmPreference(p.id) } } }.buttonStyle(.borderedProminent)
                                Button("Not right", role: .destructive) { Task { await run { try await $0.deletePreference(p.id) } } }.buttonStyle(.bordered)
                            }
                            .controlSize(.small)
                        }
                    }
                } header: { Text("Suggested by your agent") } footer: { Text("Nothing is used until you confirm it.") }
            }
            ForEach(PreferenceCategory.allCases) { cat in
                let items = data?.preferences.filter { $0.confirmed && $0.category == cat.rawValue } ?? []
                Section {
                    ForEach(items) { p in
                        Button { editing = p } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                LabeledContent(p.label, value: p.value).foregroundStyle(.primary)
                                if let c = p.confirmedAt { Text("Confirmed \(c.formatted(date: .abbreviated, time: .omitted))").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { Task { await run { try await $0.deletePreference(p.id) } } } }
                    }
                    Button { adding = cat } label: { Label("Add", systemImage: "plus") }
                } header: { Label(cat.label, systemImage: cat.symbol) }
            }
            Section {
                ForEach(permissionRows, id: \.key) { row in
                    Picker(selection: Binding(
                        get: { data?.permissions[row.key] ?? "ask" },
                        set: { v in Task { await setPermission(row.key, v) } }
                    )) {
                        Text("Ask me first").tag("ask")
                        Text("Never").tag("never")
                    } label: { Label(row.label, systemImage: row.symbol) }
                }
            } header: { Text("Permission to act") } footer: {
                Text("Kept separate from preferences: saving your shoe size is not permission to buy shoes. Your agent always asks before it sends, shares, books or spends. Passwords and card numbers are never stored here; keep them in Passwords and Wallet.")
            }
        }
        .groupedForm()
        .navigationTitle("Planning preferences")
        .inlineTitle()
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $adding) { cat in PreferenceEditor(category: cat, existing: nil) { await load() } }
        .sheet(item: $editing) { p in PreferenceEditor(category: PreferenceCategory(rawValue: p.category) ?? .other, existing: p) { await load() } }
    }

    private func load() async {
        guard let creds = store.creds else { return }
        do { data = try await AppAPI(creds: creds).preferences(); error = nil } catch { self.error = "Couldn't load preferences." }
    }

    private func run<T>(_ work: (AppAPI) async throws -> T) async {
        guard let creds = store.creds else { return }
        do { _ = try await work(AppAPI(creds: creds)); await load() } catch { store.show(error.localizedDescription) }
    }

    private func setPermission(_ key: String, _ value: String) async {
        guard let creds = store.creds else { return }
        do {
            let p = try await AppAPI(creds: creds).savePermissions([key: value])
            data?.permissions = p
        } catch { store.show(error.localizedDescription) }
    }
}

private struct PreferenceEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let category: PreferenceCategory
    let existing: PreferenceItem?
    let onSave: () async -> Void
    @State private var label = ""
    @State private var value = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            FyrForm {
                Section {
                    TextField(category.placeholder.label, text: $label).disabled(existing != nil)
                    TextField(category.placeholder.value, text: $value, axis: .vertical)
                } footer: { Text("Don't put passwords, PINs or card numbers here.") }
            }
            .groupedForm()
            .navigationTitle(existing == nil ? "Add \(category.label.lowercased())" : "Edit")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { Task { await save() } }
                        .disabled(saving || label.trimmingCharacters(in: .whitespaces).isEmpty || value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { label = existing?.label ?? ""; value = existing?.value ?? "" }
        }
        .presentationDetents([.medium])
    }

    private func save() async {
        guard let creds = store.creds else { return }
        saving = true
        defer { saving = false }
        let api = AppAPI(creds: creds)
        do {
            if let existing { _ = try await api.confirmPreference(existing.id, value: value) } else { _ = try await api.savePreference(category: category.rawValue, label: label, value: value) }
            await onSave()
            dismiss()
        } catch { store.show(error.localizedDescription) }
    }
}
