import SwiftUI
import WebKit

// Makerspace: a blank canvas where your agent builds whatever it wants, a little more each time.
// Each project is a self-contained page it ships in versions, with a build journal. You can react.

struct MakerProject: Decodable, Identifiable, Hashable {
    struct Entry: Decodable, Hashable, Identifiable { var id: String; var kind: String; var text: String; var createdAt: Date? }
    struct Version: Decodable, Hashable { var version: Int; var notes: String?; var createdAt: Date? }
    struct Reaction: Decodable, Hashable, Identifiable { var id: String; var kind: String; var text: String?; var createdAt: Date? }
    var id: String
    var title: String
    var tagline: String?
    var description: String?
    var symbol: String?
    var color: String?
    var status: String
    var version: Int
    var updatedAt: Date?
    var love: Int?
    var journal: [Entry]?
    var versions: [Version]?
    var feedback: [Reaction]?

    var runnable: Bool { version > 0 }
}

struct MakerPage: Decodable { var version: Int; var html: String; var notes: String? }

extension AppAPI {
    private struct Projects: Decodable { let projects: Lossy<MakerProject> }
    private struct One: Decodable { let project: MakerProject }
    private struct Sent: Decodable {}
    func makerProjects() async throws -> [MakerProject] { (try await send("GET", "/v1/makerspace") as Projects).projects.items }
    func makerProject(_ id: String) async throws -> MakerProject { (try await send("GET", "/v1/makerspace/\(id)") as One).project }
    func makerPage(_ id: String, version: Int?) async throws -> MakerPage {
        try await send("GET", "/v1/makerspace/\(id)/versions/\(version.map(String.init) ?? "latest")")
    }
    func makerReact(_ id: String, kind: String, text: String? = nil) async throws {
        var b: [String: Any] = ["kind": kind]
        if let text { b["text"] = text }
        let _: Sent = try await send("POST", "/v1/makerspace/\(id)/feedback", body: b)
    }
}

struct MakerspaceScreen: View {
    @Environment(AppStore.self) private var store
    @State private var projects: [MakerProject] = []
    @State private var loaded = false
    @State private var failed = false
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Your agent's own space. It builds whatever it finds worth making, and keeps coming back to make it better.")
                        .font(.subheadline).foregroundStyle(Color.pencil)
                    if loaded && projects.isEmpty {
                        EmptyCanvas()
                    }
                    if failed { ErrorBanner(text: "Couldn't load the Makerspace. Pull to try again.") }
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(projects) { p in
                            NavigationLink(value: p) { MakerTile(project: p) }.buttonStyle(.plain)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            .background(ThemedBackground())
            .navigationTitle("Makerspace")
            .navigationDestination(for: MakerProject.self) { MakerProjectScreen(projectId: $0.id, title: $0.title) }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private func load() async {
        guard let creds = store.creds else { return }
        do { projects = try await AppAPI(creds: creds).makerProjects(); failed = false } catch { failed = projects.isEmpty }
        loaded = true
    }
}

/// Nothing built yet: an empty dotted canvas, waiting.
private struct EmptyCanvas: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hammer.fill").font(.system(size: 30)).foregroundStyle(.tint)
            Text("A blank canvas").font(.title3.weight(.semibold))
            Text("Nothing here yet. When your agent starts a project, it shows up here, and you can watch it grow version by version.")
                .font(.subheadline).foregroundStyle(Color.pencil).multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 6]))
                .foregroundStyle(Color.pencil.opacity(0.5))
        }
    }
}

private struct MakerTile: View {
    let project: MakerProject

    var body: some View {
        let tint = agentColor(project.color) ?? .accentColor
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                LinearGradient(colors: [tint.opacity(0.85), tint.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: Platform.symbolName(project.symbol, fallback: "light.beacon.max"))
                    .font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(project.title).font(.headline).lineLimit(1)
                if let t = project.tagline { Text(t).font(.caption).foregroundStyle(Color.pencil).lineLimit(2) }
                HStack(spacing: 6) {
                    Text(project.status.capitalized).font(.caption2.weight(.semibold)).foregroundStyle(tint)
                    if project.version > 0 { Text("v\(project.version)").font(.caption2.monospacedDigit()).foregroundStyle(Color.pencil) }
                    if let l = project.love, l > 0 { Label("\(l)", systemImage: "heart.fill").font(.caption2).foregroundStyle(.pink) }
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .paperCard()
    }
}

struct MakerProjectScreen: View {
    @Environment(AppStore.self) private var store
    let projectId: String
    let title: String
    @State private var project: MakerProject?
    @State private var running: MakerPage?
    @State private var note = ""
    @State private var sentNote = false

    var body: some View {
        ScrollView {
            if let p = project {
                VStack(alignment: .leading, spacing: 18) {
                    if let t = p.tagline { Text(t).font(.title3).foregroundStyle(Color.pencil) }
                    if p.runnable {
                        Button { Task { await open(p, version: nil) } } label: {
                            Label("Open v\(p.version)", systemImage: "play.fill").font(.headline)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("Still on the drawing board: nothing to open yet.").font(.subheadline).foregroundStyle(Color.pencil)
                    }
                    reactions(p)
                    if let d = p.description { Text(d).font(.body) }
                    if let j = p.journal, !j.isEmpty {
                        SectionHeader(title: "Build journal", symbol: "book")
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(j) { e in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: icon(e.kind)).foregroundStyle(.tint).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(e.text).font(.subheadline)
                                        if let at = e.createdAt { Text(Fmt.ago(at)).font(.caption2).foregroundStyle(Color.pencil) }
                                    }
                                }
                            }
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading).paperCard()
                    }
                    if let vs = p.versions, vs.count > 1 {
                        SectionHeader(title: "Earlier versions", symbol: "clock.arrow.circlepath")
                        VStack(spacing: 0) {
                            ForEach(vs.dropFirst(), id: \.version) { v in
                                Button { Task { await open(p, version: v.version) } } label: {
                                    HStack {
                                        Text("v\(v.version)").font(.subheadline.monospacedDigit().weight(.semibold))
                                        Text(v.notes ?? "").font(.subheadline).foregroundStyle(Color.pencil).lineLimit(1)
                                        Spacer()
                                        Image(systemName: "play.circle").foregroundStyle(.tint)
                                    }
                                    .padding(.vertical, 10)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16).paperCard()
                    }
                }
                .padding()
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            } else {
                ProgressView().padding(.top, 60)
            }
        }
        .background(ThemedBackground())
        .navigationTitle(project?.title ?? title)
        .inlineTitle()
        .refreshable { await load() }
        .task { await load() }
        #if os(iOS)
        .fullScreenCover(item: Binding(get: { running.map { RunningPage(page: $0) } }, set: { if $0 == nil { running = nil } })) { r in
            MakerViewer(title: project?.title ?? title, page: r.page) { running = nil }
        }
        #else
        .sheet(item: Binding(get: { running.map { RunningPage(page: $0) } }, set: { if $0 == nil { running = nil } })) { r in
            MakerViewer(title: project?.title ?? title, page: r.page) { running = nil }
                .frame(minWidth: 720, idealWidth: 900, minHeight: 560, idealHeight: 700)
        }
        #endif
    }

    private func reactions(_ p: MakerProject) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                react("Love it", "heart.fill", .pink) { await send(p, "love") }
                react("Keep going", "arrow.forward.circle.fill", .accentColor) { await send(p, "keep_going") }
            }
            HStack {
                TextField("Leave your agent a note…", text: $note, axis: .vertical).lineLimit(1...4)
                Button("Send") { Task { await send(p, "note", text: note) } }
                    .disabled(note.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
            .background(Color.fieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if sentNote { Label("Sent. Your agent will see it next time it builds.", systemImage: "checkmark").font(.caption).foregroundStyle(.green) }
        }
    }

    private func react(_ label: String, _ symbol: String, _ tint: Color, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Label(label, systemImage: symbol).font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .foregroundStyle(tint)
                .background(tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "milestone": "flag.fill"
        case "idea": "lightbulb.fill"
        case "question": "questionmark.bubble.fill"
        default: "pencil"
        }
    }

    private func load() async {
        guard let creds = store.creds else { return }
        project = try? await AppAPI(creds: creds).makerProject(projectId)
    }

    private func open(_ p: MakerProject, version: Int?) async {
        guard let creds = store.creds else { return }
        do { running = try await AppAPI(creds: creds).makerPage(p.id, version: version) } catch { store.show("Couldn't open it. Try again.") }
    }

    private func send(_ p: MakerProject, _ kind: String, text: String? = nil) async {
        guard let creds = store.creds else { return }
        do {
            try await AppAPI(creds: creds).makerReact(p.id, kind: kind, text: text)
            Platform.success()
            if kind == "note" { note = ""; sentNote = true } else { store.show(kind == "love" ? "Your agent will know you loved it" : "Told your agent to keep going") }
            await load()
        } catch { store.show("Couldn't send. Try again.") }
    }
}

private struct RunningPage: Identifiable { let page: MakerPage; var id: Int { page.version } }

/// Runs a project page full screen, sealed off: no network, no links out, no access to anything in the app.
struct MakerViewer: View {
    let title: String
    let page: MakerPage
    let close: () -> Void

    var body: some View {
        NavigationStack {
            SealedPage(html: page.html)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("\(title) · v\(page.version)")
                .inlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close).keyboardShortcut(.cancelAction) } }
        }
    }
}

#if os(iOS)
private typealias PageRepresentable = UIViewRepresentable
#else
private typealias PageRepresentable = NSViewRepresentable
#endif

private struct SealedPage: PageRepresentable {
    let html: String

    /// Blocks every request the page makes: scripts and styles must be inline, images data: or blob:.
    private static let policy = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'"

    func makeCoordinator() -> Guard { Guard() }

    private func makeWeb(_ context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent() // nothing it stores outlives the viewer
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        #if os(iOS)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.contentInsetAdjustmentBehavior = .never // the page fills the screen to the edges
        #else
        web.underPageBackgroundColor = .black
        #endif
        web.loadHTMLString("<meta http-equiv=\"Content-Security-Policy\" content=\"\(Self.policy)\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" + html, baseURL: nil)
        return web
    }

    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { makeWeb(context) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    #else
    func makeNSView(context: Context) -> WKWebView { makeWeb(context) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    #endif

    final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var loaded = false
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Only the page itself (and in-page anchors); never somewhere else.
            if !loaded { loaded = true; return .allow }
            return action.request.url?.scheme == "about" ? .allow : .cancel
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    }
}
