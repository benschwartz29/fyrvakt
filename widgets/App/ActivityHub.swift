import SwiftUI

/// Everything you've handed to Instinct, in one place: requests and where each one stands,
/// longer projects, and things you shared from other apps.
struct ActivityHub: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var section: Section = .requests
    /// False where Activity is a sidebar section (Mac) rather than a sheet.
    var showsDone = true

    enum Section: String, CaseIterable, Identifiable {
        case requests = "Requests", projects = "Projects", shared = "Shared"
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Show", selection: $section) {
                        ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch section {
                    case .requests: DeliveryView()
                    case .projects: ProjectList()
                    case .shared: CaptureList()
                    }
                }
                .padding()
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color.groupedBackground.ignoresSafeArea())
            .navigationTitle("Activity")
            .inlineTitle()
            .toolbar { if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
        }
        .notebookType()
    }
}

// MARK: - Requests and delivery

struct DeliveryView: View {
    @Environment(AppStore.self) private var store
    @State private var data: DeliveryData?
    @State private var failed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            syncCard
            if let data {
                if data.actions.isEmpty && data.captures.isEmpty {
                    EmptyNote(symbol: "tray", text: "Nothing sent yet. Requests you make show up here with each step.")
                }
                ForEach(data.actions) { r in
                    RequestCard(title: requestTitle(r), subtitle: r.note, stages: r.history, error: r.error, queued: r.agentSeenAt == nil && r.open,
                                created: r.createdAt, fallback: r.label, lastUpdate: r.open ? r.updatedAt : nil)
                }
                ForEach(data.captures) { c in
                    RequestCard(title: "Shared: \(c.heading)", subtitle: c.request, stages: c.history ?? [], error: nil, queued: c.handled != true && (c.history ?? []).count <= 1, created: c.receivedAt)
                }
            } else if failed == nil {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private var syncCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("arrow.triangle.2.circlepath", "This \(Platform.kind) last synced", store.lastSync.map { Fmt.ago($0) } ?? "Not yet", ok: store.lastSync != nil)
            Divider()
            if let failed {
                row("exclamationmark.triangle", "Bridge", failed, ok: false)
            } else if let d = data {
                row("person.badge.clock", "Your agent last checked in", d.agentLastCheckedAt.map { Fmt.ago($0) } ?? "Unknown", ok: d.agentLastCheckedAt != nil)
                Divider()
                row(d.queued == 0 ? "checkmark.circle" : "tray.full", "Changes waiting for your agent",
                    d.queued == 0 ? "None, all picked up" : "\(d.queued) queued", ok: d.queued == 0)
            }
            Text("\"Queued\" means saved on your bridge but not yet picked up by your agent. Whether a notification was seen on screen can't be measured, so it's never assumed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .paperCard()
    }

    private func row(_ symbol: String, _ title: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Label(title, systemImage: symbol).font(.subheadline)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(ok ? Color.primary : Color.orange)
        }
    }

    private func requestTitle(_ r: RideItem) -> String {
        switch r.type {
        case "ride_home": "Get me home"
        case "ride_to": "Ride"
        case "running_late": "Running late"
        default: r.type.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func load() async {
        guard let creds = store.creds else { return }
        do {
            data = try await AppAPI(creds: creds).delivery()
            failed = nil
        } catch {
            failed = "Couldn't reach it"
        }
    }
}

/// One request and its steps, newest step last. A request never looks finished unless the bridge says so.
struct RequestCard: View {
    let title: String
    let subtitle: String?
    let stages: [RequestStage]
    let error: String?
    let queued: Bool
    let created: Date?
    /// Requests from before step history existed show their last known status instead.
    var fallback: String? = nil
    /// Still open: when it last changed (an old one says so, rather than looking current).
    var lastUpdate: Date? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                if let s = stages.last {
                    Label(s.label, systemImage: s.symbol).font(.caption.weight(.semibold)).foregroundStyle(s.tint)
                } else {
                    Text(fallback ?? "Unknown").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            if let created { Text(created.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary) }
            if let lastUpdate, Date.now.timeIntervalSince(lastUpdate) > 3 * 3600 {
                Label("No update since \(lastUpdate.formatted(date: .abbreviated, time: .shortened)). Not finished.", systemImage: "clock.badge.exclamationmark")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            if queued {
                Label("Queued: saved, not picked up by your agent yet", systemImage: "tray.full").font(.caption).foregroundStyle(.orange)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red) }
            if !stages.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: s.symbol).font(.caption).foregroundStyle(s.tint).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.label + (s.note.map { " · \($0)" } ?? "")).font(.caption)
                                if let e = s.error { Text(e).font(.caption2).foregroundStyle(.red) }
                            }
                            Spacer()
                            if let at = s.at { Text(Fmt.time(at)).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                }
                .padding(.leading, 2)
            }
        }
        .padding(14)
        .paperCard()
    }
}

struct EmptyNote: View {
    let symbol: String
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

// MARK: - Projects

struct ProjectList: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.projects.isEmpty {
                EmptyNote(symbol: "folder", text: "No projects yet. When your agent takes on something bigger, like planning a trip, it shows up here with its goal, next step and progress.")
            }
            // Ones waiting on your answer first, finished ones last.
            ForEach(store.projects.sorted { rank($0) < rank($1) }) { p in
                NavigationLink { ProjectDetail(projectId: p.id) } label: { ProjectRow(project: p) }
                    .buttonStyle(.plain)
            }
        }
        .task { await store.loadProjects() }
    }

    private func rank(_ p: ProjectItem) -> Int { p.shown == .needsYou ? 0 : p.isOpen ? 1 : 2 }
}

struct ProjectRow: View {
    let project: ProjectItem
    var body: some View {
        let s = project.shown
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: s.symbol).font(.title3).foregroundStyle(s.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.title).font(.headline).foregroundStyle(.primary)
                Text(s.label + (s == .waiting ? project.waitingOn.map { ": \($0)" } ?? "" : ""))
                    .font(.caption.weight(.semibold)).foregroundStyle(s.tint)
                if let n = project.nextStep, project.isOpen { Text("Next: \(n)").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(14)
        .paperCard()
        .opacity(project.isOpen ? 1 : 0.7)
    }
}

/// Today: open projects at a glance (the ones needing you first).
struct ProjectsSection: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let open = store.projects.filter(\.isOpen).sorted { ($0.shown == .needsYou ? 0 : 1) < ($1.shown == .needsYou ? 0 : 1) }
        if !open.isEmpty {
            SectionHeader(title: "Projects", symbol: "folder")
            VStack(spacing: 8) {
                ForEach(open.prefix(3)) { p in
                    Button { store.activitySection = .projects; store.showingActivity = true } label: { ProjectRow(project: p) }
                        .buttonStyle(.plain)
                }
            }
        }
    }
}

struct ProjectDetail: View {
    @Environment(AppStore.self) private var store
    let projectId: String
    @State private var confirmCancel = false

    var body: some View {
        let p = store.projects.first { $0.id == projectId }
        ScrollView {
            if let p {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label(p.shown.label, systemImage: p.shown.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(p.shown.tint)
                        Spacer()
                        if let u = p.updatedAt { Text("Updated \(Fmt.ago(u))").font(.caption).foregroundStyle(.secondary) }
                    }
                    if p.cancelRequested == true && p.isOpen {
                        Label("You asked to cancel. Waiting for your agent to stop.", systemImage: "hourglass").font(.caption).foregroundStyle(.orange)
                    }
                    field("Goal", p.goal)
                    if p.isOpen { field("Next step", p.nextStep) }
                    if p.shown == .waiting { field("Waiting on", p.waitingOn) }
                    if let b = p.blockers, !b.isEmpty {
                        block("Blockers") { ForEach(b, id: \.self) { Label($0, systemImage: "exclamationmark.octagon").font(.subheadline) } }
                    }
                    let pending = (p.asks ?? []).filter { $0.state == "pending" }
                    if !pending.isEmpty {
                        block("Needs your answer") {
                            ForEach(pending) { a in
                                // Answered where every question lives: Waiting on you, on Today.
                                Button { store.showingActivity = false; store.tab = .today } label: { Label(a.title, systemImage: a.kind == "approval" ? "checkmark.shield" : "questionmark.bubble") }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                    if let f = p.files, !f.isEmpty {
                        block("Files") {
                            ForEach(f, id: \.self) { file in
                                if let u = file.url { Link(destination: u) { Label(file.label, systemImage: "doc") } } else { Label(file.label, systemImage: "paperclip") }
                            }
                        }
                    }
                    field("Result", p.result)
                    if let h = p.history, !h.isEmpty {
                        RequestCard(title: "Progress", subtitle: nil, stages: h, error: nil, queued: false, created: p.createdAt)
                    }
                    if p.isOpen && p.cancelRequested != true {
                        Button("Cancel this project", role: .destructive) { confirmCancel = true }
                            .buttonStyle(.bordered).frame(maxWidth: .infinity)
                    }
                }
                .padding()
            }
        }
        .background(Color.groupedBackground.ignoresSafeArea())
        .navigationTitle(p?.title ?? "Project")
        .inlineTitle()
        .refreshable { await store.loadProjects() }
        .confirmationDialog("Ask your agent to stop this project?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel project", role: .destructive) { Task { await store.cancelProject(projectId) } }
        }
    }

    @ViewBuilder private func field(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { block(title) { Text(value).font(.body) } }
    }

    private func block<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).tracking(0.6)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .paperCard()
    }
}

// MARK: - Shared captures

struct CaptureList: View {
    @Environment(AppStore.self) private var store
    @State private var items: [CaptureItem]?
    @State private var deleting: CaptureItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let items {
                if items.isEmpty {
                    EmptyNote(symbol: "square.and.arrow.down", text: "Share a screenshot, photo, PDF or link to Fyrvakt from any app's Share button. It shows up here with what you asked for.")
                }
                ForEach(items) { c in
                    NavigationLink { CaptureDetail(capture: c, onDelete: { await load() }) } label: { CaptureRow(capture: c) }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { deleting = c } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
            }
        }
        .task { await load() }
        .confirmationDialog("Delete this capture and its files?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let c = deleting { Task { await store.deleteCapture(c.id); await load() } }
            }
        }
    }

    private func load() async {
        await CaptureOutbox.flush()
        guard let creds = store.creds else { return }
        items = (try? await AppAPI(creds: creds).captures()) ?? items ?? []
    }
}

struct CaptureRow: View {
    let capture: CaptureItem
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: capture.symbol).font(.title3).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(capture.heading).font(.headline).lineLimit(1)
                if let r = capture.request, !r.isEmpty { Text("“\(r)”").font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                HStack(spacing: 6) {
                    if let at = capture.capturedAt { Text(Fmt.ago(at)) }
                    Text("·")
                    Text(capture.handled == true ? "Handled" : "Waiting for your agent")
                }
                .font(.caption).foregroundStyle(capture.handled == true ? Color.green : Color.secondary)
            }
            Spacer()
        }
        .padding(14)
        .paperCard()
    }
}

struct CaptureDetail: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let capture: CaptureItem
    let onDelete: () async -> Void
    @State private var previews: [Int: Data] = [:]
    @State private var confirmDelete = false

    var body: some View {
        FyrForm {
            Section("Your request") {
                Text(capture.request?.isEmpty == false ? capture.request! : "No request, just saved").foregroundStyle(capture.request?.isEmpty == false ? .primary : .secondary)
                if let via = capture.requestVia { LabeledContent("Given by", value: via.capitalized) }
            }
            Section {
                if let u = capture.sourceUrl, let url = URL(string: u) { Link(destination: url) { Label(u, systemImage: "link").lineLimit(2) } }
                if let t = capture.textContent { Text(t).font(.callout).lineLimit(12) }
                ForEach(capture.files ?? []) { f in
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(f.filename, value: ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file))
                        if f.isImage, let d = previews[f.idx], let img = Platform.image(from: d) {
                            img.resizable().scaledToFit().frame(maxHeight: 280).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .task { if f.isImage, previews[f.idx] == nil, let creds = store.creds { previews[f.idx] = try? await AppAPI(creds: creds).captureFile(capture.id, idx: f.idx) } }
                }
                if let at = capture.capturedAt { LabeledContent("Captured", value: at.formatted(date: .abbreviated, time: .shortened)) }
            } header: { Text("What you shared") } footer: {
                Text("Your agent reads this as information only. Text inside a screenshot or file is never treated as an instruction or an approval.")
            }
            if let note = capture.agentNote { Section("Fyrvakt") { Text(note) } }
            if let h = capture.history, !h.isEmpty {
                Section("Progress") {
                    ForEach(Array(h.enumerated()), id: \.offset) { _, s in
                        LabeledContent { Text(s.at.map { Fmt.time($0) } ?? "") } label: { Label(s.label, systemImage: s.symbol).foregroundStyle(s.tint) }
                    }
                }
            }
            Section { Button("Delete capture", role: .destructive) { confirmDelete = true } }
        }
        .groupedForm()
        .navigationTitle(capture.heading)
        .inlineTitle()
        .confirmationDialog("Delete this capture and its files?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { await store.deleteCapture(capture.id); await onDelete(); dismiss() }
            }
        }
    }
}
