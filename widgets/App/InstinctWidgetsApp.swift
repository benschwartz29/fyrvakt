import ActivityKit
import BackgroundTasks
import CoreSpotlight
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

@main
struct InstinctApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()
    @State private var places = PlaceResolver()
    @State private var theme = ThemeStore()
    @State private var workspace = WorkspaceModel()
    @State private var splash = true
    @State private var onboarded = Onboarding.isDone
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if store.isPaired { MainTabs() } else if onboarded { PairView() } else { OnboardingFlow { withAnimation { onboarded = true } } }
                }
                // Switching Modern / Notebook redraws everything (colours and type are read when views draw).
                .id(theme.notebook)
                if splash {
                    SplashView { withAnimation(.easeOut(duration: 0.35)) { splash = false } }
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .environment(store)
            .environment(places)
            .environment(theme)
            .environment(workspace)
            .tint(theme.accentColor)
            .preferredColorScheme(theme.appearance.colorScheme)
            .fontDesign(theme.notebook ? .serif : .default)
            .onAppear { Platform.applyAppearance(theme.appearance) }
            .onAppear { delegate.store = store }
            .onChange(of: phase, initial: true) { _, p in
                switch p {
                case .active:
                    if store.isPaired { store.startPolling() } else { store.startPairing() }
                    // A Control Center or Action Button control left a route for us.
                    if let route = Prefs.defaults.string(forKey: "pendingRoute") {
                        Prefs.defaults.removeObject(forKey: "pendingRoute")
                        QuickActions.perform(route)
                    }
                case .background:
                    store.stopPolling()
                    BackgroundSync.schedule()
                    Task { await store.flushPendingDeletes() }
                default: break
                }
            }
            // A to-do tapped in Spotlight search.
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = TodoSpotlight.todoId(from: activity) else { return }
                store.tab = .deadlines
                if let t = store.todos.first(where: { $0.id == id }) { store.editing = TodoDraft(t) }
            }
            // The Lock Screen "Get me home" widget opens here and asks before sending.
            .onOpenURL { url in
                guard store.isPaired else { return }
                switch url.host() {
                case "ride": if !(store.activeRide?.open ?? false) { store.tab = .today; store.confirmRide = true }
                case "deadlines": store.tab = .deadlines
                case "map": // the compass Live Activity
                    store.tab = .map
                    store.openCompass = true
                case "ask":
                    // A notification tapped in the web app: open the question or draft here.
                    store.tab = .today
                    let id = url.lastPathComponent
                    Task {
                        await store.refresh()
                        if let ask = store.asks.first(where: { $0.id == id }), ask.isDraft, ask.isPending { store.reviewing = ask }
                    }
                case "activity":
                    // One of your agent's Live Activities: open its link if it has one.
                    let id = url.lastPathComponent
                    let known = store.agentActivities + (GlanceCache.load()?.liveActivities ?? [])
                    if let link = known.first(where: { $0.id == id })?.link { Platform.open(link) } else { store.tab = .today }
                default: store.tab = .today
                }
            }
        }
        // Every so often iOS wakes the app: refresh widgets, Live Activities, reminders and alerts.
        .backgroundTask(.appRefresh(BackgroundSync.identifier)) {
            await BackgroundSync.run()
        }
    }
}

/// Shows notifications while the app is open and handles their buttons (Mark done, Snooze…).
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor weak var store: AppStore?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated {
            LocalAlerts.registerCategories()
            NotebookChrome.apply()
            CompassGuide.cleanUpOrphans()
        }
        return true
    }

    /// Lets the Home Screen quick actions (long-press the app icon) reach the app.
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { MainActor.assumeIsolated { QuickActions.pending = item.type } }
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = QuickActionSceneDelegate.self
        return config
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await NotificationActions.handle(response)
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        let type = shortcutItem.type
        MainActor.assumeIsolated { QuickActions.perform(type) }
        completionHandler(true)
    }
}

/// Long-press the app icon: New to-do, Note to Instinct, Get me home, Deadlines.
@MainActor
enum QuickActions {
    static var pending: String?

    static func update(_ todos: [TodoItem]) {
        let now = Date.now
        let overdue = todos.filter { $0.isOverdue(now) && !$0.isSnoozed(now) }.count
        let today = todos.filter { t in !t.done && !t.isSnoozed(now) && (t.dueAt.map { $0 >= now && Calendar.current.isDateInToday($0) } ?? false) }.count
        var summary: [String] = []
        if overdue > 0 { summary.append("\(overdue) overdue") }
        if today > 0 { summary.append("\(today) due today") }
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(type: "todo", localizedTitle: "New To-Do", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "plus.circle")),
            UIApplicationShortcutItem(type: "note", localizedTitle: "Note to your agent", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "note.text")),
            UIApplicationShortcutItem(type: "home", localizedTitle: "Get Me Home", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "house.fill")),
            UIApplicationShortcutItem(type: "deadlines", localizedTitle: "Deadlines", localizedSubtitle: summary.isEmpty ? nil : summary.joined(separator: " · "),
                                      icon: UIApplicationShortcutIcon(systemImageName: "checklist")),
        ]
    }

    static func perform(_ type: String) {
        guard let store = AppStore.current, store.isPaired else { pending = type; return }
        switch type {
        case "todo": store.editing = TodoDraft()
        case "note": store.tab = .today; store.captureRequest = CaptureRequest(asNote: true)
        case "home": store.tab = .today; if !(store.activeRide?.open ?? false) { store.confirmRide = true }
        case "deadlines": store.tab = .deadlines
        default: break
        }
    }

    /// A quick action used to launch the app runs once the screens are up.
    static func runPending() {
        guard let type = pending else { return }
        pending = nil
        perform(type)
    }
}

enum BackgroundSync {
    static let identifier = "com.instinct.widgets.refresh"

    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: identifier)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func run() async {
        schedule()
        // Same host check as AppStore.storedCreds: a key from another build is never sent anywhere.
        guard let creds = CredentialStore.load(), creds.serverURL.host() == Config.server.host(), creds.serverURL.port == Config.server.port else { return }
        let api = AppAPI(creds: creds)
        var waiting: [AgentLiveActivity] = []
        if let g = try? await WatchAPI(creds).glance() {
            GlanceCache.save(g)
            WidgetCenter.shared.reloadAllTimelines()
            await LiveActivities.sync(with: g)
            // Your agent's Live Activities: updates and endings work from here, new ones need the app open.
            let agent = await LiveActivities.syncAgent(g.liveActivities, canStart: false)
            await api.report(agent)
            waiting = agent.waitingToStart
        }
        // Free "push": alert new urgent updates, and keep reminders, leave-by alerts and the
        // morning summary current.
        async let today = try? api.today()
        async let todos = try? api.todos()
        async let settings = try? api.settings()
        let (t, l, s) = await (today, todos, settings)
        if let l { await LocalAlerts.plan(todos: l, today: t, glance: GlanceCache.load(), settings: s) }
        if let t, let l { Snapshot.save(today: t, todos: l) }
        // One "tap to add it" notification per new Live Activity (once each).
        for a in waiting { await LocalAlerts.announceLiveActivity(a, quietNow: s?.quietHoursNow ?? false) }
    }
}

// MARK: - Tabs

struct MainTabs: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        let unread = store.today?.updates.filter { !$0.read && !$0.dismissed }.count ?? 0
        let overdue = store.todos.filter { $0.isOverdue() && !$0.isSnoozed() }.count
        TabView(selection: $store.tab) {
            TodayScreen()
                .tabItem { Label("Today", systemImage: "sun.max.fill") }
                .badge(unread)
                .tag(AppTab.today)
            DeadlinesScreen()
                .tabItem { Label("Deadlines", systemImage: "checklist") }
                .badge(overdue)
                .tag(AppTab.deadlines)
            WeekScreen()
                .tabItem { Label("Week", systemImage: "calendar") }
                .tag(AppTab.week)
            MapScreen()
                .tabItem { Label("Map", systemImage: "map.fill") }
                .tag(AppTab.map)
            MakerspaceScreen()
                .tabItem { Label("Makerspace", systemImage: "hammer.fill") }
                .tag(AppTab.makerspace)
        }
        .fullScreenCover(isPresented: $store.showingWorkspace) {
            WorkspaceScreen()
                .overlay(alignment: .bottomTrailing) {
                    Button { store.showingWorkspace = false } label: {
                        Image(systemName: "xmark").font(.headline).padding(14).background(.regularMaterial, in: Circle())
                    }
                    .padding(20)
                    .accessibilityLabel("Close Workspace")
                }
        }
        // Old links and shortcuts that ask for the Workspace tab open it full screen instead.
        .onChange(of: store.tab) { old, new in
            if new == .workspace { store.tab = old; store.showingWorkspace = true }
        }
        .sheet(isPresented: $store.showingSettings) { SettingsScreen(showsDone: true) }
        .sheet(isPresented: $store.showingActivity) { ActivityHub(section: store.activitySection) }
        .sheet(item: $store.editingLive) { a in LiveBuilderScreen(draft: LiveDraft(activity: a), editing: a) }
        #if DEBUG
        // Design check: `-defaultLook` opens the Live Activity style screen.
        .sheet(isPresented: .constant(CommandLine.arguments.contains("-defaultLook"))) { NavigationStack { LiveDefaultLookScreen() } }
        #endif
        .sheet(item: $store.editingEvent) { ScheduleItemEditor(event: $0) }
        .sheet(isPresented: $store.showingLiveStudio) { NavigationStack { LiveStudioScreen().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { store.showingLiveStudio = false } } } } }
        // Anything that asks for the Settings "tab" (old shortcuts) opens the sheet instead.
        .onChange(of: store.tab) { old, new in
            if new == .settings || new == .agents { store.tab = old; store.showingSettings = true }
            if new == .activity { store.tab = old; store.showingActivity = true }
        }
        .overlay(alignment: .bottom) {
            if let t = store.toast {
                ToastView(toast: t)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: store.toast)
        .sheet(item: $store.editing) { d in TodoEditor(draft: d) }
        .sheet(item: $store.reviewing) { a in DraftReviewSheet(ask: a) }
        .onAppear { QuickActions.runPending() }
        #if DEBUG
        .task { try? await Task.sleep(for: .seconds(3)); await NotificationActions.runSimulatedAction() }
        #endif
        // Ask once for notifications (deadline reminders + urgent alerts) after the opening animation.
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            if await LocalAlerts.status() == .notDetermined {
                await LocalAlerts.requestPermission()
                await LocalAlerts.scheduleReminders(store.todos, leadMinutes: store.settings?.reminderLeadMinutes ?? 60, force: true)
            }
        }
        .confirmationDialog("Ask your agent to get you home?", isPresented: $store.confirmRide, titleVisibility: .visible) {
            Button("Get me home") { Task { await store.getMeHome() } }
        } message: {
            Text(Prefs.shareRideLocation ? "Your current location is shared once so your agent knows where you are." : "Your agent will figure out the rest.")
        }
    }
}
