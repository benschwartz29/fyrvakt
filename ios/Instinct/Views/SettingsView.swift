import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Notifications.leadMinutesKey) private var leadMinutes = 60
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var confirmUnpair = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    LabeledContent("Bridge", value: model.credentials?.serverURL.host() ?? "—")
                    LabeledContent("Status") { LiveIndicator(lastSynced: model.lastSynced) }
                    if let synced = model.lastSynced {
                        LabeledContent("Last sync", value: synced.formatted(date: .omitted, time: .standard))
                    }
                    LabeledContent("Security") {
                        Label("HTTPS + Keychain", systemImage: "lock.fill").foregroundStyle(.green)
                    }
                }

                Section {
                    Picker("Remind me", selection: $leadMinutes) {
                        Text("Only at the deadline").tag(0)
                        Text("15 minutes before").tag(15)
                        Text("1 hour before").tag(60)
                        Text("3 hours before").tag(180)
                        Text("1 day before").tag(1440)
                    }
                    .onChange(of: leadMinutes) {
                        Task { await Notifications.scheduleDeadlineReminders(for: model.todos, force: true) }
                    }
                    LabeledContent("Notifications") {
                        switch notificationStatus {
                        case .authorized, .provisional, .ephemeral: Text("On").foregroundStyle(.green)
                        case .denied:
                            Button("Turn on in Settings") {
                                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        default:
                            Button("Allow") {
                                Task {
                                    await Notifications.requestPermission()
                                    await loadStatus()
                                }
                            }
                        }
                    }
                    LabeledContent("Agent alerts", value: model.pushRegistered && model.pushEnabledOnServer ? "Instant (push)" : "Background refresh")
                } header: {
                    Text("Reminders")
                } footer: {
                    Text("Deadline reminders are scheduled on this iPhone. Urgent updates from Instinct alert you right away with Apple push, or within minutes via background refresh otherwise.")
                }

                Section {
                    Button("Unpair This iPhone", role: .destructive) { confirmUnpair = true }
                } footer: {
                    Text("Revokes this phone's key on the bridge and deletes it from the Keychain.")
                }
            }
            .navigationTitle("Settings")
            .task { await loadStatus() }
            .confirmationDialog("Unpair this iPhone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { Task { await model.unpair() } }
            } message: {
                Text("You'll need a new pairing code to reconnect.")
            }
        }
    }

    private func loadStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
