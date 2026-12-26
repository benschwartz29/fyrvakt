import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            if model.isPaired {
                TabView(selection: $model.selectedTab) {
                    TodayView()
                        .tabItem { Label("Today", systemImage: "sun.max") }
                        .tag(AppTab.today)
                    TodoListView()
                        .tabItem { Label("To-Do", systemImage: "checklist") }
                        .tag(AppTab.todos)
                        .badge(model.todos.filter(\.isOverdue).count)
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                        .tag(AppTab.settings)
                }
            } else {
                PairingView()
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.startPolling() } else { model.stopPolling() }
        }
        .onChange(of: model.isPaired) { _, paired in
            if paired && scenePhase == .active { model.startPolling() }
        }
    }
}

/// Green pulsing dot when synced in the last minute.
struct LiveIndicator: View {
    let lastSynced: Date?
    @State private var pulse = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let live = lastSynced.map { context.date.timeIntervalSince($0) < 60 } ?? false
            HStack(spacing: 6) {
                Circle()
                    .fill(live ? Color.green : Color.gray)
                    .frame(width: 8, height: 8)
                    .overlay {
                        Circle().stroke(live ? Color.green : .clear, lineWidth: 2)
                            .scaleEffect(pulse ? 2.2 : 1)
                            .opacity(pulse ? 0 : 0.8)
                    }
                Text(live ? "Live" : "Offline")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(live ? .primary : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
            .accessibilityLabel(live ? "Live, synced recently" : "Not synced recently")
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "wifi.exclamationmark")
            .font(.footnote)
            .foregroundStyle(.red)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }
}
