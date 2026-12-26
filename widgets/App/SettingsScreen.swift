import MapKit
import SwiftUI
import UserNotifications

struct SettingsScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var showsDone = false
    @State private var notifStatus: UNAuthorizationStatus = .notDetermined
    @State private var reminders = LocalAlerts.remindersOn
    @State private var updateAlerts = LocalAlerts.updateAlertsOn
    @State private var leaveAlerts = LocalAlerts.leaveAlertsOn
    @State private var digest = LocalAlerts.digestOn
    @State private var digestTime = Calendar.current.date(bySettingHour: LocalAlerts.digestTime / 60, minute: LocalAlerts.digestTime % 60, second: 0, of: .now)!
    @State private var scheduled = 0
    @State private var travel = Prefs.travel
    @State private var google = Prefs.useGoogle
    @State private var shareLoc = Prefs.shareRideLocation
    @State private var spotlight = TodoSpotlight.enabled
    @State private var confirmUnpair = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            FyrForm {
                Section {
                    NavigationLink { AppearanceScreen() } label: {
                        Label("Appearance", systemImage: "paintpalette.fill")
                    }
                    NavigationLink { PreferencesScreen() } label: {
                        Label("Planning preferences", systemImage: "person.text.rectangle")
                    }
                } footer: { Text("Theme, accent colour, app icon and what shows on Today. Planning preferences are sizes, addresses and travel defaults your agent can use, kept apart from permission to act.") }
                notifications
                RemindersSection(message: $message)
                HomeSection(message: $message)
                Section {
                    Picker("Getting around", selection: $travel) {
                        ForEach(TravelMode.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: travel) { Prefs.travel = travel }
                    Toggle("Open directions in Google Maps", isOn: $google).onChange(of: google) { Prefs.useGoogle = google }
                    Toggle("Share my location with Get me home", isOn: $shareLoc).onChange(of: shareLoc) { Prefs.shareRideLocation = shareLoc }
                    Toggle("Show to-dos in Spotlight", isOn: $spotlight).onChange(of: spotlight) {
                        TodoSpotlight.enabled = spotlight
                        Task { if spotlight { await TodoSpotlight.reindex(store.todos) } else { await TodoSpotlight.clear() } }
                    }
                } header: { Text("Maps") } footer: {
                    Text("Lime scooter uses cycling directions (scooters ride the bike lanes). Get me home sends your agent your current spot once, so it knows where to pick you up. Your location is never tracked in the background.")
                }
                #if os(iOS)
                Section {
                    NavigationLink { AgentsScreen() } label: { Label("Agents", systemImage: "person.2.wave.2.fill") }
                } footer: { Text("Your personal agent, plus any others you connect.") }
                Section {
                    NavigationLink { LiveActivitiesSettingsScreen() } label: { Label("Live Activities", systemImage: "rectangle.badge.sparkles") }
                } footer: { Text("Everything about Live Activities: what's running, presets, your default look and who can start them.") }
                #endif
                ApproveSection()
                DevicesSection()
                Section {
                    LabeledContent("Server", value: Config.server.host() ?? "")
                    if let t = store.lastSync { LabeledContent("Last synced", value: Fmt.ago(t)) }
                    Button("Sync now") { Task { await store.refresh(full: true) } }
                    Button("Unpair this \(Platform.kind)", role: .destructive) { confirmUnpair = true }
                } header: { Text("Connection") } footer: {
                    Text("Your device key is kept in the \(Platform.kind) Keychain and is only ever sent to your bridge.")
                }
            }
            .groupedForm()
            .toolbar {
                if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .navigationTitle("Settings")
            .task { notifStatus = await LocalAlerts.status() }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
            .confirmationDialog(Platform.kind == "Mac" ? "Unpair this Mac? It stops syncing until you pair again." : "Unpair this iPhone? Widgets and Live Activities stop updating until you pair again.", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { Task { await store.unpair() } }
            }
        }
        #if os(iOS)
        // Settings is itself a sheet, so the Live Activity editor opens from here while it's showing.
        .sheet(item: Binding(get: { store.editingLive }, set: { store.editingLive = $0 })) { a in
            LiveBuilderScreen(draft: LiveDraft(activity: a), editing: a)
        }
        #endif
    }

    private var notifications: some View {
        Section {
            switch notifStatus {
            case .denied:
                Button { Platform.openNotificationSettings() } label: {
                    Label("Notifications are off — turn them on in Settings", systemImage: "bell.slash.fill").foregroundStyle(.red)
                }
            case .notDetermined:
                Button { Task { await LocalAlerts.requestPermission(); notifStatus = await LocalAlerts.status() } } label: {
                    Label("Turn on notifications", systemImage: "bell.badge.fill")
                }
            default:
                Label("Notifications are on", systemImage: "bell.fill").foregroundStyle(.green)
            }
            Toggle("Deadline reminders", isOn: $reminders).onChange(of: reminders) {
                LocalAlerts.remindersOn = reminders
                Task { await LocalAlerts.scheduleReminders(store.todos, leadMinutes: store.settings?.reminderLeadMinutes ?? 60, force: true) }
            }
            Toggle("Leave-by alerts", isOn: $leaveAlerts).onChange(of: leaveAlerts) {
                LocalAlerts.leaveAlertsOn = leaveAlerts
                replan()
            }
            Toggle("Morning summary", isOn: $digest).onChange(of: digest) {
                LocalAlerts.digestOn = digest
                replan()
            }
            if digest {
                DatePicker("Summary time", selection: $digestTime, displayedComponents: .hourAndMinute).onChange(of: digestTime) {
                    let c = Calendar.current.dateComponents([.hour, .minute], from: digestTime)
                    LocalAlerts.digestTime = (c.hour ?? 8) * 60 + (c.minute ?? 0)
                    replan()
                }
            }
            Toggle("Alerts for important updates", isOn: $updateAlerts).onChange(of: updateAlerts) { LocalAlerts.updateAlertsOn = updateAlerts }
            Button("Send a test notification") { LocalAlerts.sendTest() }
                .disabled(notifStatus == .denied || notifStatus == .notDetermined)
        } header: { Text("Notifications") } footer: {
            Text("All of these are scheduled on this device, so they arrive on time even with no signal. Deadline reminders have Mark done and Snooze buttons (long-press, or use them on your Apple Watch). Leave-by alerts come 10 minutes before and when it's time to go, with a Directions button. Important updates from your agent alert you when the app syncs.\(scheduled > 0 ? " \(scheduled) scheduled right now." : "")")
        }
        .task { scheduled = await LocalAlerts.pendingCount() }
    }

    private func replan() {
        Task {
            await LocalAlerts.plan(todos: store.todos, today: store.today, glance: store.glance, settings: store.settings, force: true)
            scheduled = await LocalAlerts.pendingCount()
        }
    }
}

private struct RemindersSection: View {
    @Environment(AppStore.self) private var store
    @Binding var message: String?
    @State private var quietOn = false
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var loaded = false

    var body: some View {
        Section {
            if let s = store.settings {
                Picker("Remind me", selection: Binding(get: { s.reminderLeadMinutes }, set: { v in Task { message = await store.saveSettings(["reminder_lead_minutes": v]) } })) {
                    ForEach(s.reminderLeadOptions, id: \.self) { Text(Self.lead($0)).tag($0) }
                }
                Toggle("Quiet hours", isOn: $quietOn).onChange(of: quietOn) { if loaded { save() } }
                if quietOn {
                    DatePicker("From", selection: $start, displayedComponents: .hourAndMinute).onChange(of: start) { if loaded { save() } }
                    DatePicker("Until", selection: $end, displayedComponents: .hourAndMinute).onChange(of: end) { if loaded { save() } }
                }
            } else {
                ProgressView()
            }
        } header: { Text("Reminders") } footer: {
            Text("During quiet hours only urgent updates make a sound; the rest wait silently for you.")
        }
        .task(id: store.settings?.quietHours) { load() }
    }

    private func load() {
        loaded = false
        if let q = store.settings?.quietHours {
            quietOn = q.enabled
            start = Self.parse(q.start) ?? start
            end = Self.parse(q.end) ?? end
        }
        DispatchQueue.main.async { loaded = true }
    }

    private func save() {
        let body: [String: Any] = ["quiet_hours": ["enabled": quietOn, "start": Self.hhmm(start), "end": Self.hhmm(end)]]
        Task { message = await store.saveSettings(body) }
    }

    static func lead(_ m: Int) -> String {
        switch m {
        case 0: "Only when due"
        case 1440: "1 day before"
        case let x where x % 60 == 0: "\(x / 60) hour\(x == 60 ? "" : "s") before"
        default: "\(m) min before"
        }
    }

    static func parse(_ s: String) -> Date? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: .now)
    }

    static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

private struct HomeSection: View {
    @Environment(AppStore.self) private var store
    @Binding var message: String?
    @State private var address = ""
    @State private var saving = false

    var body: some View {
        Section {
            if let h = store.settings?.home {
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.label).font(.subheadline.weight(.semibold))
                    if h.label != h.address { Text(h.address).font(.caption).foregroundStyle(.secondary) }
                }
                Button("Directions home") { Destination(name: "Home", coordinate: .init(latitude: h.lat, longitude: h.lon), address: h.address).open() }
                Button("Remove home", role: .destructive) { Task { message = await store.saveSettings(["home": NSNull()]) } }
            }
            HStack {
                TextField(store.settings?.home == nil ? "Home address" : "Change address", text: $address)
                    .addressField()
                    .submitLabel(.done)
                    .onSubmit(save)
                if saving { ProgressView() } else if !address.isEmpty { Button("Save", action: save) }
            }
        } header: { Text("Home") } footer: {
            Text("Used for Get me home and the house pin on the map.")
        }
    }

    private func save() {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        saving = true
        Task {
            message = await store.saveSettings(["home": ["address": a]])
            if message == nil { address = "" }
            saving = false
        }
    }
}

private struct ApproveSection: View {
    @Environment(AppStore.self) private var store
    @State private var code = ""
    @State private var pending: String?
    @State private var result: String?
    @State private var working = false

    var body: some View {
        Section {
            HStack {
                TextField("Code from your watch", text: $code)
                    .allCaps()
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onChange(of: code) { code = String(code.uppercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(12)) }
                if working { ProgressView() } else {
                    Button("Connect") { lookup() }.disabled(code.count < 6)
                }
            }
            if let r = result { Text(r).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Apple Watch & other devices") } footer: {
            Text("A device that wants to connect shows a short code. Only approve a code you're looking at on your own device.")
        }
        .confirmationDialog("Connect \(pending ?? "")?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            Button("Connect \(pending ?? "")") {
                working = true
                Task {
                    result = await store.confirmApprove(code: code)
                    code = ""
                    working = false
                }
            }
        } message: {
            Text("It will be able to see your to-dos, schedule and updates.")
        }
    }

    private func lookup() {
        working = true
        result = nil
        Task {
            switch await store.approve(code: code) {
            case .success(let name): pending = name
            case .failure(let e): result = e.localizedDescription
            }
            working = false
        }
    }
}

private struct DevicesSection: View {
    @Environment(AppStore.self) private var store
    @State private var removing: PairedDevice?

    var body: some View {
        Section("Paired devices") {
            if store.devices.isEmpty { Text("Loading…").foregroundStyle(.secondary) }
            ForEach(store.devices) { d in
                HStack {
                    Image(systemName: d.name.localizedCaseInsensitiveContains("watch") ? "applewatch" : d.name.localizedCaseInsensitiveContains("web") ? "safari" : "iphone")
                        .foregroundStyle(.tint).frame(width: 24)
                    VStack(alignment: .leading) {
                        Text(d.name + (d.thisDevice ? " (this \(Platform.kind))" : ""))
                        if let s = d.lastSeenAt { Text("Last seen \(Fmt.ago(s))").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if !d.thisDevice {
                        Button("Remove", role: .destructive) { removing = d }.font(.subheadline).buttonStyle(.borderless)
                    }
                }
            }
        }
        .task { await store.loadDevices() }
        .confirmationDialog("Remove \(removing?.name ?? "")? It stops getting updates right away.", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let d = removing { Task { await store.removeDevice(d) } } }
        }
    }
}

#if os(iOS)
/// The one place for Live Activities.
struct LiveActivitiesSettingsScreen: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        @Bindable var theme = theme
        FyrForm {
            LiveActivitySection()
            Section("Look and presets") {
                    NavigationLink { LiveStudioScreen() } label: { Label("Presets and build your own", systemImage: "square.grid.2x2") }
                Toggle(isOn: $theme.showLive) { Label("Show “Live now” on Today", systemImage: "rectangle.stack") }
            }
        }
        .groupedForm()
        .navigationTitle("Live Activities")
        .inlineTitle()
    }
}

struct LiveActivitySection: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        let _ = store.activityTick
        let g = store.glance
        // Instinct's own countdowns; your agent's are listed (and removed) in the section below.
        let running = LiveActivities.current.filter { $0.activityState == .active && $0.attributes.kind != .custom }
        Section {
            if let ev = g?.nextEvent, ev.leaveBy != nil {
                Button { store.startActivity { try LiveActivities.startLeave(ev) } } label: {
                    Label("Leave-by countdown · \(ev.title)", systemImage: "figure.walk")
                }
            }
            if let t = g?.nextDue, t.dueAt != nil {
                Button { store.startActivity { try LiveActivities.startDeadline(t) } } label: {
                    Label("Deadline countdown · \(t.title)", systemImage: "checklist")
                }
            }
            if let r = g?.ride, r.open {
                Button { store.startActivity { try LiveActivities.startRide(r) } } label: {
                    Label("Track my ride on the Lock Screen", systemImage: "car.fill")
                }
            }
            Toggle(isOn: $store.autoLeave) { Label("Auto-start leave-by countdowns", systemImage: "wand.and.stars") }
            NavigationLink { LiveDefaultLookScreen() } label: { Label("Default look", systemImage: "paintbrush.pointed") }
            if !running.isEmpty {
                Button("End \(running.count == 1 ? "Live Activity" : "all \(running.count) Live Activities")", role: .destructive) {
                    Task { await store.endActivities() }
                }
            }
        } header: { Text("Live Activities") } footer: {
            Text("Countdowns on your Lock Screen and in the Dynamic Island. Long-press a to-do or leave-by banner to start one. Auto-start kicks in within 90 minutes of a leave-by time.")
        }
        Section {
            Toggle(isOn: $store.agentActivitiesAllowed) { Label("Let your agent add Live Activities", systemImage: "light.beacon.max") }
            ForEach(store.agentActivities) { a in
                HStack(spacing: 10) {
                    Image(systemName: Platform.symbolName(a.symbol)).foregroundStyle(agentColor(a.color).map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint)).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title).lineLimit(1)
                        if let v = a.shortValue() { Text(v).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    Button("Edit") { store.editingLive = a }.font(.subheadline).buttonStyle(.borderless)
                    Button("Remove", role: .destructive) { Task { await store.dismissAgentActivity(a) } }
                        .font(.subheadline).buttonStyle(.borderless)
                }
            }
        } header: { Text("From your agent") } footer: {
            Text("Your agent can put its own timers, countdowns and progress on your Lock Screen. New ones appear when you open the app or tap its notification (a free Apple account can't start them in the background). Updates and endings arrive in the background.")
        }
    }
}
#endif
