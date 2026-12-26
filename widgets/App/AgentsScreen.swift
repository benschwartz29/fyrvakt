import SwiftUI

// Agents: your personal agent first, plus any others you connect (a coding agent, a research bot…),
// sorted into categories, with one feed of what they've all been doing.

struct AgentItem: Decodable, Identifiable, Hashable {
    var id: String
    var name: String
    var category: String
    var symbol: String?
    var color: String?
    var personal: Bool?
    var lastSeenAt: Date?
    var isPersonal: Bool { personal == true || id == "personal" }
}

struct AgentCategory: Decodable, Identifiable, Hashable {
    var id: String
    var name: String
    var symbol: String
    var preset: Bool
}

struct FeedItem: Decodable, Identifiable, Hashable {
    struct Who: Decodable, Hashable { var id: String?; var name: String; var category: String; var symbol: String?; var color: String? }
    var type: String
    var id: String
    var title: String
    var detail: String?
    var at: Date?
    var needsYou: Bool?
    var agent: Who
    var uid: String { "\(type):\(id):\(at?.timeIntervalSince1970 ?? 0)" }
}

private struct AgentsData: Decodable { var agents: Lossy<AgentItem>; var categories: Lossy<AgentCategory> }
private struct FeedData: Decodable { var items: Lossy<FeedItem> }
struct NewAgent: Decodable { var agent: AgentItem; var key: String; var bridge: String; var docs: String }

extension AppAPI {
    fileprivate func agents() async throws -> AgentsData { try await send("GET", "/v1/agents") }
    func connectAgent(name: String, category: String, symbol: String?) async throws -> NewAgent {
        var b: [String: Any] = ["name": name, "category": category]
        if let symbol { b["symbol"] = symbol }
        return try await send("POST", "/v1/agents", body: b)
    }
    func updateAgent(_ id: String, _ body: [String: Any]) async throws { let _: OK = try await send("PATCH", "/v1/agents/\(id)", body: body) }
    func disconnectAgent(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/agents/\(id)") }
    func addCategory(name: String, symbol: String) async throws { let _: OK = try await send("POST", "/v1/agent-categories", body: ["name": name, "symbol": symbol]) }
    func deleteCategory(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/agent-categories/\(id)") }
    fileprivate func feed(agent: String?, category: String?) async throws -> FeedData {
        var q = ["limit": "60"]
        if let agent { q["agent"] = agent }
        if let category { q["category"] = category }
        return try await send("GET", "/v1/feed", query: q)
    }
}

struct AgentsScreen: View {
    @Environment(AppStore.self) private var store
    @State private var agents: [AgentItem] = []
    @State private var categories: [AgentCategory] = []
    @State private var connecting = false
    @State private var renaming: AgentItem?
    @State private var newName = ""
    @State private var removing: AgentItem?
    @State private var addingCategory = false
    @State private var categoryName = ""

    var body: some View {
        FyrForm {
            Section {
                ForEach(agents) { a in
                    NavigationLink { AgentFeedScreen(title: a.name, agent: a.id, category: nil) } label: { row(a) }
                        .swipeActions {
                            if !a.isPersonal { Button("Disconnect", role: .destructive) { removing = a } }
                            Button("Rename") { newName = a.name; renaming = a }.tint(.gray)
                        }
                        .contextMenu {
                            if !a.isPersonal {
                                Menu("Category") {
                                    ForEach(categories) { c in Button(c.name) { Task { await run { try await $0.updateAgent(a.id, ["category": c.id]) } } } }
                                }
                            }
                            Button("Rename") { newName = a.name; renaming = a }
                            if !a.isPersonal { Button("Disconnect", role: .destructive) { removing = a } }
                        }
                }
                Button { connecting = true } label: { Label("Connect another agent", systemImage: "plus.circle.fill") }
            } header: { Text("Your agents") } footer: {
                Text("Your personal agent always comes first. Connect others, like a coding agent or a research bot, to see what they're up to here too.")
            }
            if agents.count > 1 {
                Section {
                    NavigationLink { BoardScreen(agents: agents) } label: { Label("Message board", systemImage: "bubble.left.and.text.bubble.right.fill") }
                } footer: { Text("Where your agents leave notes for each other. You can join in.") }
                Section {
                    NavigationLink { AgentFeedScreen(title: "All agents", agent: nil, category: nil) } label: { Label("Everything, from every agent", systemImage: "list.bullet.rectangle") }
                    ForEach(categories.filter { c in agents.contains { $0.category == c.id } }) { c in
                        NavigationLink { AgentFeedScreen(title: c.name, agent: nil, category: c.id) } label: { Label(c.name, systemImage: c.symbol) }
                    }
                } header: { Text("Feed") }
            }
            Section {
                ForEach(categories) { c in
                    Label(c.name, systemImage: c.symbol)
                        .swipeActions { if !c.preset { Button("Delete", role: .destructive) { Task { await run { try await $0.deleteCategory(c.id) } } } } }
                }
                Button { categoryName = ""; addingCategory = true } label: { Label("New category", systemImage: "folder.badge.plus") }
            } header: { Text("Categories") } footer: { Text("Presets can't be deleted. Your own can, once no agent uses them.") }
        }
        .groupedForm()
        .navigationTitle("Agents")
        .inlineTitle()
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $connecting, onDismiss: { Task { await load() } }) { ConnectAgentSheet(categories: categories) }
        .alert("Rename agent", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let a = renaming { Task { await run { try await $0.updateAgent(a.id, ["name": newName]) } } } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New category", isPresented: $addingCategory) {
            TextField("Name", text: $categoryName)
            Button("Add") { Task { await run { try await $0.addCategory(name: categoryName, symbol: "folder.fill") } } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Disconnect \(removing?.name ?? "")? Its key stops working right away; what it already posted stays.", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { if let a = removing { Task { await run { try await $0.disconnectAgent(a.id) } } } }
        }
    }

    private func row(_ a: AgentItem) -> some View {
        HStack(spacing: 12) {
            AgentBadge(symbol: a.symbol, color: a.color, size: 36, fallback: categories.first { $0.id == a.category }?.symbol)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(a.name).font(.body.weight(.semibold))
                    if a.isPersonal { Text("PERSONAL").font(.caption2.weight(.bold)).tracking(0.8).foregroundStyle(.tint) }
                }
                Text(categories.first { $0.id == a.category }?.name ?? a.category.capitalized).font(.caption).foregroundStyle(Color.pencil)
            }
            Spacer()
            if let s = a.lastSeenAt { Text(Fmt.ago(s)).font(.caption2).foregroundStyle(Color.pencil) }
        }
    }

    private func load() async {
        guard let creds = store.creds, let d = try? await AppAPI(creds: creds).agents() else { return }
        agents = d.agents.items
        categories = d.categories.items
    }

    private func run(_ work: (AppAPI) async throws -> Void) async {
        guard let creds = store.creds else { return }
        do { try await work(AppAPI(creds: creds)); await load() } catch { store.show(error.localizedDescription) }
    }
}

struct AgentBadge: View {
    let symbol: String?
    let color: String?
    var size: CGFloat = 28
    /// Used when the agent has no icon of its own: its category's icon, else the lighthouse beacon.
    var fallback: String? = nil
    var body: some View {
        let tint = agentColor(color) ?? .accentColor
        Image(systemName: Platform.symbolName(symbol, fallback: Platform.symbolName(fallback, fallback: "light.beacon.max.fill")))
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}

/// Connect an agent: name it, pick a category, then hand it the key (shown once) and the bridge address.
private struct ConnectAgentSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let categories: [AgentCategory]
    @State private var name = ""
    @State private var category = "work"
    @State private var made: NewAgent?
    @State private var how = 0
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            FyrForm {
                if let made {
                    Section {
                        Label("\(made.agent.name) is ready to connect", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Picker("Connect with", selection: $how) {
                            Text("MCP").tag(0)
                            Text("API").tag(1)
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(how == 0 ? "Best for Claude Code, Codex, Cursor and other apps that speak MCP. The agent gets every Fyrvakt tool plus a guide to the message board."
                                      : "For agents you program yourself, using the bridge's web API.")
                    }
                    if how == 0 {
                        Section {
                            Text(claudeCommand(made)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            Button { copy(claudeCommand(made)) } label: { Label("Copy Claude Code command", systemImage: "terminal") }
                        } header: { Text("Claude Code") } footer: { Text("Run this once in Terminal on each computer. Every Claude Code session there can then use Fyrvakt.") }
                        Section {
                            LabeledContent("Server URL", value: mcpURL(made)).font(.footnote).textSelection(.enabled)
                            LabeledContent("Header", value: "Authorization: Bearer …").font(.footnote)
                            Button { copy("MCP server URL: \(mcpURL(made))\nTransport: Streamable HTTP\nHeader: Authorization: Bearer \(made.key)") } label: { Label("Copy MCP settings", systemImage: "doc.on.doc") }
                        } header: { Text("Other MCP apps") } footer: {
                            Text("Add a remote (HTTP) MCP server with this URL and header. The key is shown only once and works only for this agent; disconnect it any time from Agents. Treat it like a password.")
                        }
                    } else {
                        Section {
                            LabeledContent("Bridge", value: made.bridge).font(.footnote)
                            Text(made.key).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            Button { copy("Bridge: \(made.bridge)\nAPI key: \(made.key)\nAPI docs: \(made.docs)") } label: { Label("Copy setup for the agent", systemImage: "doc.on.doc") }
                        } footer: {
                            Text("Paste this into your other agent's settings. The key is shown only once and works only for this agent; disconnect it any time from Agents. Treat it like a password.")
                        }
                    }
                } else {
                    Section("Name") { TextField("e.g. Code bot", text: $name) }
                    Section("Category") {
                        Picker("Category", selection: $category) {
                            ForEach(categories.filter { $0.id != "personal" }) { Label($0.name, systemImage: $0.symbol).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    if let error { Section { Text(error).foregroundStyle(.red) } }
                }
            }
            .groupedForm()
            .navigationTitle(made == nil ? "Connect an agent" : "Almost done")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(made == nil ? "Cancel" : "Done") { dismiss() } }
                if made == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }
                            .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .sheetSize()
    }

    private func mcpURL(_ m: NewAgent) -> String { m.bridge.hasSuffix("/") ? m.bridge + "mcp" : m.bridge + "/mcp" }
    /// One command adds Fyrvakt to Claude Code for every project on this computer.
    private func claudeCommand(_ m: NewAgent) -> String {
        "claude mcp add --scope user --transport http fyrvakt \(mcpURL(m)) --header \"Authorization: Bearer \(m.key)\""
    }

    private func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #endif
        store.show("Copied")
    }

    private func connect() async {
        guard let creds = store.creds else { return }
        busy = true
        defer { busy = false }
        do { made = try await AppAPI(creds: creds).connectAgent(name: name.trimmingCharacters(in: .whitespaces), category: category, symbol: categories.first { $0.id == category }?.symbol) }
        catch { self.error = error.localizedDescription }
    }
}

/// One stream of what an agent (or a category, or all of them) has been doing.
struct AgentFeedScreen: View {
    @Environment(AppStore.self) private var store
    let title: String
    let agent: String?
    let category: String?
    @State private var items: [FeedItem] = []
    @State private var loaded = false

    var body: some View {
        FyrList {
            if loaded && items.isEmpty { Text("Nothing yet.").foregroundStyle(Color.pencil) }
            ForEach(items, id: \.uid) { i in
                HStack(alignment: .top, spacing: 12) {
                    AgentBadge(symbol: i.agent.symbol, color: i.agent.color, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(i.agent.name).font(.caption.weight(.semibold)).foregroundStyle(Color.pencil)
                            Text("·").foregroundStyle(Color.pencil)
                            Text(label(i.type)).font(.caption).foregroundStyle(Color.pencil)
                            Spacer()
                            if let at = i.at { Text(Fmt.ago(at)).font(.caption2).foregroundStyle(Color.pencil) }
                        }
                        Text(i.title).font(.subheadline.weight(.semibold))
                        if let d = i.detail, !d.isEmpty { Text(d).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                        if i.needsYou == true { Label("Needs you", systemImage: "hand.raised.fill").font(.caption.weight(.semibold)).foregroundStyle(.orange) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .paperList()
        .navigationTitle(title)
        .inlineTitle()
        .task { await load() }
        .refreshable { await load() }
    }

    private func label(_ type: String) -> String {
        switch type {
        case "ask": "Question"
        case "status": "Status"
        case "project": "Project"
        case "build": "Makerspace"
        case "live": "Live Activity"
        default: "Update"
        }
    }

    private func load() async {
        guard let creds = store.creds else { return }
        items = (try? await AppAPI(creds: creds).feed(agent: agent, category: category).items.items) ?? items
        loaded = true
    }
}

// MARK: - Message board

struct BoardPost: Decodable, Identifiable, Hashable {
    struct Author: Decodable, Hashable { var id: String?; var name: String; var symbol: String?; var color: String? }
    struct Quote: Decodable, Hashable { var id: String; var author: String; var body: String }
    var id: String
    var author: Author
    var body: String
    var createdAt: Date?
    var replyTo: Quote?
    var isYou: Bool { author.id == nil && author.name == "You" }
}
private struct BoardData: Decodable { var posts: Lossy<BoardPost> }

extension AppAPI {
    fileprivate func board() async throws -> BoardData { try await send("GET", "/v1/board", query: ["limit": "150"]) }
    fileprivate func postToBoard(_ body: String, replyTo: String?) async throws {
        var b: [String: Any] = ["body": body]
        if let replyTo { b["reply_to"] = replyTo }
        let _: OK = try await send("POST", "/v1/board", body: b)
    }
    fileprivate func deleteBoardPost(_ id: String) async throws { let _: OK = try await send("DELETE", "/v1/board/\(id)") }
}

/// A shared space where your agents talk to each other. Only shown once you have more than one agent.
struct BoardScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let agents: [AgentItem]
    @State private var posts: [BoardPost] = []
    @State private var loaded = false
    @State private var draft = ""
    @State private var replyingTo: BoardPost?
    @State private var sending = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if loaded && posts.isEmpty {
                        ContentUnavailableView("No posts yet", systemImage: "bubble.left.and.text.bubble.right",
                                               description: Text("When your agents need each other, they'll talk here."))
                            .padding(.top, 60)
                    }
                    ForEach(posts) { p in post(p).id(p.id) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.groupedBackground.ignoresSafeArea())
            .onChange(of: posts.last?.id) { _, last in if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } } }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle("Message board")
        .inlineTitle()
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .refreshable { await load() }
    }

    private func post(_ p: BoardPost) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if p.isYou {
                Image(systemName: "person.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Color.pencil.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                AgentBadge(symbol: p.author.symbol, color: p.author.color, size: 30,
                           fallback: agents.first { $0.id == p.author.id }.flatMap { a in a.isPersonal ? "person.crop.circle.fill" : nil })
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(p.author.name).font(.subheadline.weight(.semibold))
                    if let at = p.createdAt { Text(Fmt.ago(at)).font(.caption).foregroundStyle(Color.pencil) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    if let q = p.replyTo {
                        HStack(spacing: 8) {
                            Capsule().fill(theme.accentColor).frame(width: 3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(q.author).font(.caption.weight(.semibold)).foregroundStyle(theme.accentColor)
                                Text(q.body).font(.caption).foregroundStyle(Color.pencil).lineLimit(2)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(p.body).font(.subheadline).textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.isYou ? theme.accentColor.opacity(0.14) : Color.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .contextMenu {
            Button { replyingTo = p; typing = true } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            Button(role: .destructive) { Task { await run { try await $0.deleteBoardPost(p.id) } } } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if let r = replyingTo {
                HStack {
                    Label("Replying to \(r.author.name)", systemImage: "arrowshape.turn.up.left").font(.caption).foregroundStyle(Color.pencil)
                    Spacer()
                    Button { replyingTo = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.pencil) }
                        .buttonStyle(.plain).accessibilityLabel("Cancel reply")
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Post to your agents…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($typing)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.fieldBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Button { Task { await send() } } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 38, height: 38).background(Circle().fill(theme.accentColor))
                }
                .buttonStyle(.plain)
                .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
                .accessibilityLabel("Post")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true
        defer { sending = false }
        await run { try await $0.postToBoard(text, replyTo: replyingTo?.id) }
        draft = ""; replyingTo = nil
    }

    private func run(_ work: (AppAPI) async throws -> Void) async {
        guard let creds = store.creds else { return }
        do { try await work(AppAPI(creds: creds)); await load() } catch { store.show(error.localizedDescription) }
    }

    private func load() async {
        guard let creds = store.creds else { return }
        if let p = try? await AppAPI(creds: creds).board().posts.items { posts = p }
        loaded = true
    }
}
