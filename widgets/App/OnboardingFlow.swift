import SwiftUI
import UserNotifications
#if os(iOS)
import ActivityKit
import UIKit
#endif

enum Onboarding {
    static var isDone: Bool {
        get { Prefs.defaults.bool(forKey: "onboarded") }
        set { Prefs.defaults.set(newValue, forKey: "onboarded") }
    }
}

/// First run: show what Instinct does before asking for anything, then ask for each permission with a reason.
struct OnboardingFlow: View {
    let done: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var page = 0
    private let last = 4

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < last {
                    Button("Skip") { withAnimation { page = last } }
                        .font(.system(.body, design: Theme.design))
                        .foregroundStyle(Color.pencil)
                }
            }
            .frame(height: 44)
            .padding(.horizontal)

            TabView(selection: $page) {
                DayPage().tag(0)
                LockScreenPage().tag(1)
                PermissionsPage().tag(2)
                AgentsPage().tag(3)
                ConnectPage(done: finish).tag(4)
            }
            #if os(iOS)
            .tabViewStyle(.page(indexDisplayMode: .never))
            #endif

            HStack(spacing: 7) {
                ForEach(0...last, id: \.self) { i in
                    Capsule().fill(i == page ? theme.accentColor : Color.rule)
                        .frame(width: i == page ? 18 : 7, height: 7)
                }
            }
            .animation(.snappy, value: page)
            .accessibilityHidden(true)
            .padding(.bottom, 14)

            Button {
                if page < last { withAnimation { page += 1 } } else { finish() }
            } label: {
                Text(page < last ? "Continue" : "Connect my agent")
                    .font(.system(.headline, design: Theme.design))
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
            .sensoryFeedback(.selection, trigger: page)
        }
        .background(Color.groupedBackground.ignoresSafeArea())
    }

    private func finish() {
        Onboarding.isDone = true
        done()
    }
}

/// Headline and copy shared by every page.
private struct PageText: View {
    let title: String
    let copy: String
    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(.largeTitle, design: Theme.design).weight(.medium))
                .multilineTextAlignment(.center)
            Text(copy)
                .font(.system(.body, design: Theme.design))
                .foregroundStyle(Color.pencil)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
    }
}

private struct DayPage: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                PageText(title: "Your day, already handled",
                         copy: "Your agent keeps your schedule, deadlines and errands in order. Fyrvakt puts it in your pocket.")
                VStack(spacing: 10) {
                    sample("NEXT · 2:00 PM", "Econ 201", "Leave by 1:38 · 14 min walk", "figure.walk")
                    sample("DUE TONIGHT", "Problem set 4", "11:59 PM", "checklist")
                    sample("FROM YOUR AGENT", "Your refill is ready", "Walgreens on Guadalupe, open till 9", "light.beacon.max")
                }
                .padding(.horizontal, 24)
            }
            .padding(.top, 12)
        }
    }

    private func sample(_ eyebrow: String, _ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(theme.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrow).font(.system(.caption2, design: Theme.design).weight(.semibold)).tracking(0.8).foregroundStyle(theme.accentColor)
                Text(title).font(.system(.headline, design: Theme.design))
                Text(detail).font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil)
            }
            Spacer()
        }
        .padding(14)
        .paperCard()
        .accessibilityElement(children: .combine)
    }
}

private struct LockScreenPage: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                PageText(title: "On your Lock Screen",
                         copy: "When it's time to go, a live countdown sits on your Lock Screen and in the Dynamic Island. No unlocking needed.")
                VStack(spacing: 14) {
                    // A Live Activity, drawn the way it appears on the Lock Screen.
                    HStack(spacing: 14) {
                        Image(systemName: "figure.walk")
                            .font(.title2)
                            .foregroundStyle(theme.accentColor)
                            .symbolEffect(.pulse, isActive: !reduceMotion)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LEAVE BY 1:38 PM").font(.system(.caption, design: Theme.design).weight(.semibold)).tracking(0.8).foregroundStyle(theme.accentColor)
                            Text("Econ 201 · UTC 3.102").font(.system(.headline, design: Theme.design)).foregroundStyle(.white)
                        }
                        Spacer()
                        Text("12:04").font(.system(.title, design: Theme.design).weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    }
                    .padding(16)
                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    HStack(spacing: 14) {
                        widget("Next up", "Problem set 4", "due in 6h")
                        widget("Get me home", "~12 min walk", "~5 min scooter")
                    }
                }
                .padding(.horizontal, 24)
                .modifier(Float(active: !reduceMotion))
            }
            .padding(.top, 12)
        }
        .accessibilityElement(children: .combine)
    }

    private func widget(_ eyebrow: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(eyebrow, systemImage: "light.beacon.max").font(.system(.caption, design: Theme.design).weight(.semibold)).foregroundStyle(theme.accentColor)
            Text(title).font(.system(.headline, design: Theme.design)).lineLimit(2)
            Spacer(minLength: 0)
            Text(detail).font(.system(.caption, design: Theme.design)).foregroundStyle(Color.pencil)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
        .paperCard(radius: 20)
    }
}

/// A slow, gentle bob, so the mock reads as "live".
private struct Float: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active {
            content.phaseAnimator([0.0, -6.0]) { view, y in view.offset(y: y) } animation: { _ in .easeInOut(duration: 2.2) }
        } else {
            content
        }
    }
}

private struct PermissionsPage: View {
    @Environment(AppStore.self) private var store
    @State private var notifications: UNAuthorizationStatus = .notDetermined
    @State private var asking = false

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                PageText(title: "A few permissions",
                         copy: "Each one is optional. Here's what it's for.")
                VStack(spacing: 10) {
                    PermissionRow(symbol: "bell.badge.fill", title: "Notifications",
                                  reason: "Reminders before deadlines, when to leave, and anything urgent from your agent.",
                                  state: notifications == .authorized || notifications == .provisional ? .granted : notifications == .denied ? .denied : .ask) {
                        Task {
                            _ = await LocalAlerts.requestPermission()
                            notifications = await LocalAlerts.status()
                        }
                    }
                    PermissionRow(symbol: "location.fill", title: "Location while using",
                                  reason: "Real travel times to your next class and the nearest train. Never tracked in the background.",
                                  state: store.location.denied ? .denied : store.location.status == .notDetermined ? .ask : .granted) {
                        Task { _ = await store.location.current(timeout: 8) }
                    }
                    #if os(iOS)
                    PermissionRow(symbol: "rectangle.badge.checkmark", title: "Live Activities",
                                  reason: "Countdowns and arrows on your Lock Screen and in the Dynamic Island.",
                                  state: ActivityAuthorizationInfo().areActivitiesEnabled ? .granted : .denied) {}
                    #endif
                }
                .padding(.horizontal, 24)
            }
            .padding(.top, 12)
        }
        .task { notifications = await LocalAlerts.status() }
    }
}

private struct PermissionRow: View {
    enum State { case ask, granted, denied }
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let title: String
    let reason: String
    let state: State
    let ask: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(theme.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(.headline, design: Theme.design))
                Text(reason).font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch state {
            case .granted:
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    .accessibilityLabel("Allowed")
            case .ask:
                Button("Allow", action: ask).buttonStyle(.bordered).controlSize(.small)
            case .denied:
                Button("Settings") { openSettings() }.buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(14)
        .paperCard()
    }

    private func openSettings() {
        #if os(iOS)
        Platform.open(URL(string: UIApplication.openSettingsURLString)!)
        #else
        Platform.openNotificationSettings()
        #endif
    }
}

/// Bring your other agents in: anything that speaks MCP, sharing one message board.
private struct AgentsPage: View {
    @Environment(ThemeStore.self) private var theme
    private let agents: [(String, String, Color)] = [
        ("Claude Code", "chevron.left.forwardslash.chevron.right", .purple),
        ("Research", "magnifyingglass", .indigo),
        ("Budget", "dollarsign", .green),
    ]
    var body: some View {
        VStack(spacing: 26) {
            Spacer()
            VStack(spacing: 10) {
                ForEach(Array(agents.enumerated()), id: \.offset) { i, a in
                    HStack(spacing: 10) {
                        Image(systemName: a.1).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30).background(a.2.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text(a.0).font(.system(.subheadline, design: Theme.design).weight(.semibold))
                        Spacer()
                        Text(["Shipped the fix", "6 sources ready", "Under budget"][i])
                            .font(.system(.caption, design: Theme.design)).foregroundStyle(Color.pencil)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .offset(x: CGFloat(i - 1) * 10)
                }
            }
            .frame(maxWidth: 320)
            .accessibilityHidden(true)
            PageText(title: "All your agents",
                     copy: "Connect Claude Code, Codex or any agent that speaks MCP. They share a message board, and only you approve what they do.")
            Spacer()
        }
    }
}

private struct ConnectPage: View {
    let done: () -> Void
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        VStack(spacing: 26) {
            Spacer()
            Image(systemName: "link.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(theme.accentColor)
                .accessibilityHidden(true)
            PageText(title: "Connect your agent",
                     copy: "One short code links this iPhone to your agent.")
            Spacer()
        }
    }
}
