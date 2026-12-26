import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

@main
struct InstinctMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate

    var body: some Scene {
        Window("Fyrvakt", id: "main") {
            MacRoot()
                .environment(delegate.store)
                .environment(delegate.places)
                .environment(delegate.theme)
                .environment(delegate.workspace)
                .tint(delegate.theme.accentColor)
                .preferredColorScheme(delegate.theme.appearance.colorScheme)
                .notebookType()
                .onAppear { Platform.applyAppearance(delegate.theme.appearance) }
                .frame(minWidth: 820, minHeight: 560)
        }
        .defaultSize(width: 1060, height: 760)
        .commands { MacCommands(store: delegate.store) }

        // Lives in the menu bar, so Instinct keeps syncing (and alerting) with the window closed.
        MenuBarExtra {
            MenuBarPanel()
                .environment(delegate.store)
                .environment(delegate.theme)
                .tint(delegate.theme.accentColor)
                .preferredColorScheme(delegate.theme.appearance.colorScheme)
                .notebookType()
        } label: {
            MenuBarLabel(store: delegate.store)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let store = AppStore()
    let places = PlaceResolver()
    let theme = ThemeStore()
    let workspace = WorkspaceModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        LocalAlerts.registerCategories()
        CapturePanel.shared.store = store
        CapturePanel.shared.theme = theme
        if CapturePanel.enabled { CapturePanel.shared.registerHotKey() }
        #if DEBUG
        DebugSnapshot.start(store)
        #endif
        if store.isPaired {
            store.startPolling()
            Task {
                if await LocalAlerts.status() == .notDetermined { await LocalAlerts.requestPermission() }
            }
        }
    }

    /// Closing the window keeps the app running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon with no window open brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MacWindow.show() }
        return true
    }

    /// Deletes wait a few seconds for Undo; send them before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await store.flushPendingDeletes()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let tappedItself = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        await NotificationActions.handle(response)
        if tappedItself { await MainActor.run { MacWindow.show() } }
    }
}

enum MacWindow {
    /// Brings the main window forward (reopening it if it was closed).
    @MainActor static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "Fyrvakt" }), w.canBecomeMain {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
        }
    }
    @MainActor static var openMain: (() -> Void)?
}

// MARK: - Window

struct MacRoot: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var splash = true

    var body: some View {
        ZStack {
            if store.isPaired { MacMain() } else { PairView().onAppear { store.startPairing() } }
            if splash {
                SplashView { withAnimation(.easeOut(duration: 0.35)) { splash = false } }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .onAppear { MacWindow.openMain = { openWindow(id: "main") } }
        .onChange(of: store.isPaired) { _, paired in
            if paired { store.startPolling() }
        }
    }
}

struct MacMain: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        @Bindable var store = store
        let unread = store.today?.updates.filter { !$0.read && !$0.dismissed }.count ?? 0
        let overdue = store.todos.filter { $0.isOverdue() && !$0.isSnoozed() }.count
        let waiting = store.projects.filter { $0.shown == .needsYou }.count
        NavigationSplitView {
            // Drawn by hand: macOS paints a normal sidebar with the app's built-in (red) accent and
            // ignores the colour picked in Appearance.
            List {
                Section {
                    SidebarRow(tab: .today, title: "Today", symbol: "sun.max.fill", badge: unread)
                    SidebarRow(tab: .deadlines, title: "Deadlines", symbol: "checklist", badge: overdue)
                    SidebarRow(tab: .week, title: "Week", symbol: "calendar")
                    SidebarRow(tab: .workspace, title: "Workspace", symbol: "square.grid.2x2.fill")
                    SidebarRow(tab: .map, title: "Map", symbol: "map.fill")
                    SidebarRow(tab: .makerspace, title: "Makerspace", symbol: "hammer.fill")
                }
                Section {
                    SidebarRow(tab: .activity, title: "Activity", symbol: "tray.full.fill", badge: waiting)
                    SidebarRow(tab: .agents, title: "Agents", symbol: "person.2.wave.2.fill")
                    SidebarRow(tab: .settings, title: "Settings", symbol: "gearshape.fill")
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    LivePill(lastSync: store.lastSync)
                    Spacer()
                    Button { Task { await store.refresh(full: true) } } label: { Image(systemName: "arrow.clockwise").foregroundStyle(theme.accentColor) }
                        .buttonStyle(.borderless).help("Sync now (⌘R)")
                }
                .padding(10)
            }
        } detail: {
            switch store.tab {
            case .today: TodayScreen()
            case .deadlines: DeadlinesScreen()
            case .week: WeekScreen()
            case .map: MapScreen()
            case .workspace: WorkspaceScreen()
            case .makerspace: MakerspaceScreen()
            case .activity: ActivityHub(section: store.activitySection, showsDone: false).id(store.activitySection)
            case .agents: NavigationStack { AgentsScreen() }
            case .settings: MacSettings()
            }
        }
        // The Mac shows these as sidebar sections rather than sheets, so the buttons that open them go there.
        .onChange(of: store.showingWorkspace) { _, on in if on { store.showingWorkspace = false; store.tab = .workspace } }
        .onChange(of: store.showingActivity) { _, on in if on { store.showingActivity = false; store.tab = .activity } }
        .onChange(of: store.showingSettings) { _, on in if on { store.showingSettings = false; store.tab = .settings } }
        .sheet(item: $store.editingEvent) { ScheduleItemEditor(event: $0) }
        .overlay(alignment: .bottom) {
            if let t = store.toast {
                ToastView(toast: t)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: store.toast)
        .sheet(item: $store.editing) { d in TodoEditor(draft: d) }
        .sheet(item: $store.reviewing) { a in DraftReviewSheet(ask: a) }
        .confirmationDialog("Ask your agent to get you home?", isPresented: $store.confirmRide, titleVisibility: .visible) {
            Button("Get me home") { Task { await store.getMeHome() } }
        } message: {
            Text(Prefs.shareRideLocation ? "This Mac's location is shared once so your agent knows where you are." : "Your agent will figure out the rest.")
        }
    }
}

private struct SidebarRow: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let tab: AppTab
    let title: String
    let symbol: String
    var badge = 0

    var body: some View {
        let selected = store.tab == tab
        Button { store.tab = tab } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(selected ? theme.accentColor : Color.pencil)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular, design: .serif))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
                if badge > 0 {
                    Text("\(badge)").font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Color.pencil)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? theme.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The shared Settings screen, plus Mac-only options.
struct MacSettings: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var quickCapture = CapturePanel.enabled
    @State private var loginError: String?

    var body: some View {
        VStack(spacing: 0) {
            SettingsScreen()
            Divider()
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Open Fyrvakt when I log in", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, on in
                            do {
                                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                                loginError = nil
                            } catch {
                                loginError = "Couldn't change that: \(error.localizedDescription)"
                                launchAtLogin = SMAppService.mainApp.status == .enabled
                            }
                        }
                    if let e = loginError { Text(e).font(.caption).foregroundStyle(.red) }
                    Text("Fyrvakt stays in your menu bar when the window is closed.").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Quick capture with ⌃⌥Space", isOn: $quickCapture)
                        .onChange(of: quickCapture) { _, on in
                            CapturePanel.enabled = on
                            if on { CapturePanel.shared.registerHotKey() } else { CapturePanel.shared.unregisterHotKey() }
                        }
                    Text("Press Control-Option-Space in any app to add a to-do or send your agent a note.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
        }
    }
}

struct MacCommands: Commands {
    let store: AppStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New To-Do") { store.editing = TodoDraft(); MacWindow.show() }
                .keyboardShortcut("n")
                .disabled(!store.isPaired)
            Button("Note to your agent…") { store.tab = .today; store.captureRequest = CaptureRequest(asNote: true); MacWindow.show() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!store.isPaired)
            Button("Quick Capture (⌃⌥Space)") { CapturePanel.shared.show() }
                .disabled(!store.isPaired)
            Button("Plan from Text…") { store.tab = .deadlines; store.planRequest = true; MacWindow.show() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!store.isPaired)
        }
        CommandMenu("Go") {
            Button("Today") { store.tab = .today }.keyboardShortcut("1")
            Button("Deadlines") { store.tab = .deadlines }.keyboardShortcut("2")
            Button("Week") { store.tab = .week }.keyboardShortcut("3")
            Button("Workspace") { store.tab = .workspace }.keyboardShortcut("4")
            Button("Map") { store.tab = .map }.keyboardShortcut("5")
            Button("Makerspace") { store.tab = .makerspace }.keyboardShortcut("6")
            Button("Activity") { store.tab = .activity }.keyboardShortcut("7")
            Button("Agents") { store.tab = .agents }.keyboardShortcut("8")
            Divider()
            Button("Move Overdue to Tomorrow") { Task { await store.moveOverdueToTomorrow() } }
                .disabled(store.overdue.isEmpty)
            Button("Sync Now") { Task { await store.refresh(full: true) } }.keyboardShortcut("r")
            Button("Get Me Home…") { store.tab = .today; store.confirmRide = true }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(!store.isPaired)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { store.tab = .settings; MacWindow.show() }.keyboardShortcut(",")
        }
    }
}

// MARK: - Menu bar

struct MenuBarLabel: View {
    let store: AppStore

    // Menu bar labels must stay simple (a timer in here makes SwiftUI redraw forever).
    // It refreshes on every sync, which is often enough for a minutes countdown.
    var body: some View {
        let _ = store.lastSync
        let now = Date.now
        let open = store.todos.filter { !$0.done && !$0.isSnoozed(now) }
        let overdue = open.contains { $0.isOverdue(now) }
        let next = open.filter { $0.dueAt.map { $0 > now } ?? false }.min { $0.dueAt! < $1.dueAt! }
        if let d = next?.dueAt, !overdue {
            Label(Countdown.short(d, now: now), systemImage: "light.beacon.max").labelStyle(.titleAndIcon)
        } else {
            Image(systemName: overdue ? "exclamationmark.circle.fill" : "light.beacon.max")
        }
    }
}

struct MenuBarPanel: View {
    @Environment(AppStore.self) private var store
    @State private var capture = ""
    @State private var confirmHome = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Fyrvakt", systemImage: "light.beacon.max").font(.headline).labelStyle(TintedIconLabel())
                    Spacer()
                    LivePill(lastSync: store.lastSync)
                }
                if !store.isPaired {
                    Text("Not connected yet. Open Fyrvakt to pair this Mac.").foregroundStyle(.secondary)
                    Button("Open Fyrvakt") { MacWindow.show() }.buttonStyle(.borderedProminent)
                } else {
                    if let s = store.today?.agentStatus, !s.isStale(now) {
                        HStack(spacing: 6) {
                            Circle().fill(s.state == "error" ? AnyShapeStyle(Color.red) : s.state == "done" ? AnyShapeStyle(.green) : AnyShapeStyle(.tint)).frame(width: 7, height: 7)
                            Text(s.label).lineLimit(1)
                        }
                        .font(.subheadline)
                    }
                    if let e = store.error { Text(e).font(.caption).foregroundStyle(.red) }
                    live(now)
                    nextEvent(now)
                    todos(now)
                    updates(now)
                    TextField("Capture a to-do (\"call mom tomorrow 5pm\")", text: $capture)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let t = capture
                            // Cleared only once it's saved, so a failed send keeps the text.
                            Task { if await store.capture(t, asNote: false, due: nil) { capture = "" } }
                        }
                    if let toast = store.toast { Text(toast.text).font(.caption).foregroundStyle(.secondary) }
                }
                Divider()
                HStack {
                    Button("Open Fyrvakt") { MacWindow.show() }
                    if store.isPaired {
                        if let r = store.activeRide, r.open {
                            Text(r.label).font(.caption).foregroundStyle(.green)
                        } else {
                            Button(confirmHome ? "Send it?" : "Get me home") {
                                if confirmHome { confirmHome = false; Task { await store.getMeHome() } } else { confirmHome = true }
                            }
                            .tint(confirmHome ? .green : nil)
                            .disabled(store.busy)
                        }
                    }
                    Spacer()
                    Button("Quit") { NSApp.terminate(nil) }
                }
                .controlSize(.small)
            }
            .padding(14)
            .frame(width: 360)
        }
        .onDisappear { confirmHome = false }
    }

    /// Your agent's Live Activities (the Mac has no Lock Screen for them).
    @ViewBuilder
    private func live(_ now: Date) -> some View {
        let items = store.agentActivities.filter { $0.endAt.map { $0 > now } ?? true }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("LIVE").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                ForEach(items) { a in
                    Button {
                        if let link = a.link { Platform.open(link) } else { store.tab = .today; MacWindow.show() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: Platform.symbolName(a.symbol))
                                .foregroundStyle(agentColor(a.color).map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint)).frame(width: 16)
                            Text(a.title).lineLimit(1)
                            Spacer()
                            if let v = a.shortValue(now: now) { Text(v).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private func nextEvent(_ now: Date) -> some View {
        if let ev = (store.today?.schedule ?? []).first(where: { !$0.allDay && ($0.start.map { $0 > now } ?? false) || $0.isHappening(now) }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ev.isHappening(now) ? "NOW" : "NEXT").font(.caption2.weight(.heavy)).foregroundStyle(ev.isHappening(now) ? .green : .secondary)
                Text(ev.title).font(.subheadline.weight(.semibold))
                HStack(spacing: 6) {
                    if let s = ev.start { Text(Fmt.time(s)) }
                    if let l = ev.location { Text("· \(l)").lineLimit(1) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let leave = ev.leaveBy, leave > now.addingTimeInterval(-900), !ev.isHappening(now) {
                    Text(leave > now ? "Leave by \(Fmt.time(leave)) · in \(Fmt.span(leave.timeIntervalSince(now)))" : "Leave now")
                        .font(.caption.weight(.semibold)).foregroundStyle(leave < now ? .red : .orange)
                }
            }
        }
    }

    @ViewBuilder
    private func todos(_ now: Date) -> some View {
        let open = store.todos.filter { !$0.done && !$0.isSnoozed(now) }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
            .prefix(5)
        if !open.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("TO-DO").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                ForEach(Array(open)) { t in
                    HStack(spacing: 8) {
                        Button { Task { await store.toggle(t) } } label: {
                            Image(systemName: "circle").foregroundStyle(t.level == .urgent ? .red : .secondary)
                        }
                        .buttonStyle(.plain).help("Mark done")
                        Text(t.title).lineLimit(1)
                        Spacer()
                        if let d = t.dueAt {
                            Text(Countdown.short(d, now: now)).font(.caption.monospacedDigit()).foregroundStyle(Fmt.dueColor(t, now: now))
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private func updates(_ now: Date) -> some View {
        let unread = (store.today?.updates ?? []).filter { !$0.read && !$0.dismissed && ($0.expiresAt.map { $0 > now } ?? true) }
        if !unread.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(unread.count) NEW UPDATE\(unread.count == 1 ? "" : "S")").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                ForEach(unread.prefix(3)) { u in
                    Button {
                        store.tab = .today
                        MacWindow.show()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: u.symbol).foregroundStyle(u.level == .urgent ? AnyShapeStyle(.red) : u.level == .high ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint)).frame(width: 16)
                            Text(u.title).lineLimit(1)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                }
            }
        }
    }
}
