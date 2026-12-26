import SwiftUI
import WatchKit

// MARK: - Shared bits

/// A row on Home that opens a screen, with an optional count badge.
struct MenuRow<Destination: View>: View {
    let symbol: String
    let title: String
    var count = 0
    var countTint: Color = .red
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 20)
                Text(title).font(.system(size: 15, weight: .medium, design: Theme.design)).foregroundStyle(Paper.ink)
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(countTint, in: Capsule())
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Paper.pencil)
            }
            .paperCard(11)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Double Tap (pinch twice, Series 9 / Ultra 2 and later) runs this button. Ignored on older watchOS.
    @ViewBuilder func doubleTapAction() -> some View {
        if #available(watchOS 11, *) { handGestureShortcut(.primaryAction) } else { self }
    }
}

private struct EmptyState: View {
    let symbol: String
    let text: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Paper.pencil)
            Text(text).font(.system(size: 14, design: Theme.design)).foregroundStyle(Paper.pencil).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }
}

// MARK: - Waiting on you

struct AsksView: View {
    @Environment(WatchStore.self) private var store
    @State private var loaded = false

    var body: some View {
        List {
            if loaded && store.pendingAsks.isEmpty { EmptyState(symbol: "checkmark.circle", text: "Nothing waiting on you.") }
            ForEach(store.pendingAsks) { a in
                NavigationLink { AskDetail(ask: a) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(a.kindLabel, systemImage: a.symbol)
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
                        Text(a.title).font(.system(size: 15, weight: .medium, design: Theme.design)).lineLimit(3)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Waiting on you")
        .task { await store.loadAsks(); loaded = true }
    }
}

struct AskDetail: View {
    @Environment(WatchStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let ask: WAsk
    @State private var reply = ""
    @State private var confirmSend = false
    @State private var sending = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Kicker(text: ask.kindLabel, color: .orange)
                Text(ask.title).font(.system(size: 17, weight: .semibold, design: Theme.design)).fixedSize(horizontal: false, vertical: true)
                if let b = ask.body { Text(b).font(.system(size: 14, design: Theme.design)).foregroundStyle(Paper.pencil) }
                if let d = ask.draft {
                    VStack(alignment: .leading, spacing: 3) {
                        if let to = d.to { Text("To \(to)").font(.system(size: 12)).foregroundStyle(Paper.pencil) }
                        if let s = d.subject { Text(s).font(.system(size: 13, weight: .semibold)) }
                        Text(d.body ?? "").font(.system(size: 13)).lineLimit(8)
                    }
                    .paperCard(8)
                    // Sending something on your behalf always asks once more.
                    Button { confirmSend = true } label: { Label("Send", systemImage: "paperplane.fill") }
                        .buttonStyle(PillStyle(filled: true, tint: Theme.accent))
                    Button("Discard") { Task { await go("discard") } }.buttonStyle(PillStyle(filled: false))
                    Text("To change the wording, use your iPhone.").font(.system(size: 11)).foregroundStyle(Paper.pencil)
                } else {
                    let options = ask.options?.isEmpty == false ? ask.options! : (ask.kind == "approval" ? ["Approve", "Decline"] : ["Yes", "No"])
                    ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                        if i == 0 {
                            Button(o) { Task { await go(o) } }.buttonStyle(PillStyle(filled: true, tint: Theme.accent)).doubleTapAction()
                        } else {
                            Button(o) { Task { await go(o) } }.buttonStyle(PillStyle(filled: false))
                        }
                    }
                    TextField("Reply…", text: $reply)
                        .onSubmit { if !reply.isEmpty { Task { await go(nil, text: reply) } } }
                }
                Button("Later") { Task { await store.later(ask); dismiss() } }
                    .font(.system(size: 13)).buttonStyle(.plain).foregroundStyle(Paper.pencil).padding(.top, 2)
            }
            .disabled(sending)
        }
        .navigationTitle(ask.kind == "draft" ? "Draft" : "Answer")
        .confirmationDialog("Send this \(ask.draft?.channel == "message" ? "message" : "email")?", isPresented: $confirmSend, titleVisibility: .visible) {
            Button("Send") { Task { await go("send") } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func go(_ choice: String?, text: String? = nil) async {
        sending = true
        defer { sending = false }
        if await store.answer(ask, choice: choice, text: text) { dismiss() }
    }
}

// MARK: - Capture (dictate, scribble or type)

struct CaptureView: View {
    @Environment(WatchStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var asNote = false
    @State private var sent: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Picker("Save as", selection: $asNote) {
                    Text("To-do").tag(false)
                    Text("Tell your agent").tag(true)
                }
                .pickerStyle(.navigationLink)
                TextField(asNote ? "What should your agent do?" : "What needs doing?", text: $text)
                    .onSubmit { Task { await send() } }
                Text(asNote ? "Your agent reads it and acts on it." : "Say a time, like \"Friday 5pm\", and it becomes the deadline.")
                    .font(.system(size: 11)).foregroundStyle(Paper.pencil).multilineTextAlignment(.center)
                if let sent { Label(sent, systemImage: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.green) }
                if let e = store.error { Text(e).font(.system(size: 11)).foregroundStyle(.red) }
            }
        }
        .navigationTitle(asNote ? "Note" : "To-do")
    }

    private func send() async {
        guard await store.capture(text, asNote: asNote) else { return }
        sent = asNote ? "Sent to your agent" : "Added"
        text = ""
        try? await Task.sleep(for: .seconds(1))
        dismiss()
    }
}

// MARK: - Updates

struct UpdatesView: View {
    @Environment(WatchStore.self) private var store
    @State private var loaded = false

    var body: some View {
        List {
            if loaded && store.updates.isEmpty { EmptyState(symbol: "bell.slash", text: "No updates.") }
            ForEach(store.updates) { u in
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if let at = u.createdAt { Text(at.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(Paper.pencil) }
                            Text(u.title).font(.system(size: 16, weight: .semibold, design: Theme.design))
                            if let b = u.body { Text(b).font(.system(size: 14, design: Theme.design)) }
                        }
                    }
                    .task { await store.markRead(u) }
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Circle().fill(u.read == true ? Color.clear : (u.priority == "urgent" ? .red : Theme.accent)).frame(width: 7, height: 7).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.title).font(.system(size: 14, weight: u.read == true ? .regular : .semibold, design: Theme.design)).lineLimit(2)
                            if let at = u.createdAt { Text(at, style: .relative).font(.system(size: 11)).foregroundStyle(Paper.pencil) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Updates")
        .task { await store.loadUpdates(); loaded = true }
    }
}

// MARK: - Projects

struct ProjectsView: View {
    @Environment(WatchStore.self) private var store
    @State private var loaded = false

    var body: some View {
        let list = store.projects.sorted { ($0.shown == "needs_you" ? 0 : $0.isOpen ? 1 : 2) < ($1.shown == "needs_you" ? 0 : $1.isOpen ? 1 : 2) }
        List {
            if loaded && list.isEmpty { EmptyState(symbol: "folder", text: "No projects yet.") }
            ForEach(list) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Label(p.label, systemImage: p.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.shown == "needs_you" ? .orange : p.shown == "finished" ? .green : p.shown == "failed" ? .red : Theme.accent)
                    Text(p.title).font(.system(size: 15, weight: .medium, design: Theme.design)).lineLimit(2)
                    if p.isOpen, let n = p.shown == "waiting" ? p.waitingOn : p.nextStep {
                        Text(n).font(.system(size: 12)).foregroundStyle(Paper.pencil).lineLimit(2)
                    }
                }
                .padding(.vertical, 2)
                .opacity(p.isOpen ? 1 : 0.6)
            }
            if list.contains(where: { $0.shown == "needs_you" }) {
                NavigationLink("Answer questions") { AsksView() }.foregroundStyle(.orange)
            }
        }
        .navigationTitle("Projects")
        .task { await store.loadProjects(); loaded = true }
    }
}

// MARK: - Trains (Austin MetroRail)

struct TrainsView: View {
    @Environment(WatchStore.self) private var store
    @State private var loaded = false

    var body: some View {
        @Bindable var store = store
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            List {
                if !store.stations.isEmpty {
                    Picker("Station", selection: $store.stationSlug) {
                        ForEach(store.stations) { Text($0.name).tag($0.slug) }
                    }
                    .pickerStyle(.navigationLink)
                    .onChange(of: store.stationSlug) { Task { await store.loadTrains() } }
                }
                if loaded && store.departures.isEmpty { EmptyState(symbol: "tram", text: "No more trains today.") }
                ForEach(store.departures) { d in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.direction == "north" ? "To Leander" : "To Downtown").font(.system(size: 14, weight: .medium))
                            Text(d.expected.formatted(date: .omitted, time: .shortened) + (d.live == true ? (d.delayS ?? 0) >= 120 ? " · \((d.delayS ?? 0) / 60) min late" : " · on time" : ""))
                                .font(.system(size: 11)).foregroundStyle((d.delayS ?? 0) >= 120 ? .orange : Paper.pencil)
                        }
                        Spacer()
                        let mins = max(0, Int(d.expected.timeIntervalSince(ctx.date) / 60))
                        Text(mins == 0 ? "Now" : mins >= 90 ? "\(mins / 60)h" : "\(mins)m")
                            .font(.system(size: 18, weight: .semibold).monospacedDigit())
                            .foregroundStyle(d.live == true ? .green : Paper.ink)
                    }
                }
                if store.departures.contains(where: { $0.live == true }) {
                    Label("Green times are live", systemImage: "dot.radiowaves.left.and.right").font(.system(size: 10)).foregroundStyle(.green)
                }
            }
        }
        .navigationTitle("MetroRail")
        .task {
            await store.loadTrains()
            loaded = true
            // Times move: refresh every 30 seconds while this is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await store.loadTrains()
            }
        }
    }
}
