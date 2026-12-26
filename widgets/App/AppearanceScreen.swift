import SwiftUI
import WidgetKit
#if os(iOS)
import UIKit
#endif

/// The look of the app, kept live so every screen redraws the moment you change something.
@MainActor
@Observable
final class ThemeStore {
    init() {
        // The rebrand switches everyone to the Fyrvakt teal once; after that your own pick sticks.
        Theme.adoptBrandOnce()
        accent = Theme.accentChoice
        customHex = Theme.customHex
    }

    var accent = Theme.accentChoice { didSet { Theme.accentChoice = accent; changed() } }
    var customHex = Theme.customHex { didSet { Theme.customHex = customHex; changed() } }
    var appearance = Theme.appearance {
        didSet {
            Theme.appearance = appearance
            Platform.applyAppearance(appearance)
        }
    }
    var briefing = Theme.briefingStyle { didSet { Theme.briefingStyle = briefing } }
    /// Modern (SF Pro, neutral) or Notebook (serif on warm paper).
    var notebook = Theme.notebookStyle {
        didSet {
            Theme.notebookStyle = notebook
            #if os(iOS)
            NotebookChrome.apply()
            #endif
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    var tintedBackground = Theme.tintedBackground { didSet { Theme.tintedBackground = tintedBackground } }
    var startTab = Theme.defaults.string(forKey: "startTab") ?? "today" { didSet { Theme.defaults.set(startTab, forKey: "startTab") } }
    var showBriefing = ThemeStore.flag("showBriefing") { didSet { Theme.defaults.set(showBriefing, forKey: "showBriefing") } }
    var showSchedule = ThemeStore.flag("showSchedule") { didSet { Theme.defaults.set(showSchedule, forKey: "showSchedule") } }
    var showWins = ThemeStore.flag("showWins") { didSet { Theme.defaults.set(showWins, forKey: "showWins") } }
    var showUpdates = ThemeStore.flag("showUpdates") { didSet { Theme.defaults.set(showUpdates, forKey: "showUpdates") } }
    /// "Live now": your agent's Live Activities on Today.
    var showLive = ThemeStore.flag("showLive") { didSet { Theme.defaults.set(showLive, forKey: "showLive") } }

    private static func flag(_ key: String) -> Bool { Theme.defaults.object(forKey: key) as? Bool ?? true }

    var accentColor: Color { accent == .custom ? Color(hex: customHex) : accent.stops.0 }
    var gradient: [Color] { accent == .custom ? [Color(hex: customHex), Color(hex: customHex).opacity(0.72)] : [accent.stops.0, accent.stops.1] }

    /// Page background: the usual grey, optionally washed with the accent.
    var background: Color { .groupedBackground }
    var backgroundWash: Color { tintedBackground ? accentColor.opacity(0.07) : .clear }

    static var initialTab: AppTab {
        switch Theme.defaults.string(forKey: "startTab") {
        case "deadlines": .deadlines
        case "week": .week
        case "map": .map
        case "workspace": .workspace
        default: .today
        }
    }

    func reset() {
        accent = .custom
        customHex = Theme.brandHex
        appearance = .system
        notebook = false
        briefing = .subtle
        tintedBackground = false
        startTab = "today"
        showBriefing = true
        showSchedule = true
        showWins = true
        showUpdates = true
        showLive = true
    }

    /// Widgets and Live Activities read the colour when they redraw.
    private func changed() {
        WidgetCenter.shared.reloadAllTimelines()
        #if os(iOS)
        AppStore.current?.pushTheme() // the watch follows this phone's accent
        #endif
    }
}

/// Grey page background with the optional accent wash.
struct ThemedBackground: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View { theme.background.overlay(theme.backgroundWash).ignoresSafeArea() }
}

struct AppearanceScreen: View {
    @Environment(ThemeStore.self) private var theme
    @State private var custom = Color.red
    #if os(iOS)
    @State private var icon = UIApplication.shared.alternateIconName
    @State private var iconError: String?
    #endif

    private let columns = [GridItem(.adaptive(minimum: 52), spacing: 12)]

    var body: some View {
        @Bindable var theme = theme
        FyrForm {
            Section { preview } header: { Text("Preview") }

            Section {
                Picker("Style", selection: $theme.notebook) {
                    Text("Modern").tag(false)
                    Text("Notebook").tag(true)
                }
                .pickerStyle(.segmented)
                Picker("Appearance", selection: $theme.appearance) {
                    ForEach(ThemeAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: { Text("Theme") } footer: {
                Text("Modern uses the system font on clean, neutral cards. Notebook is the original serif-on-paper look. Tab and title bars switch fully the next time you open the app.")
            }

            Section {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(ThemeAccent.allCases.filter { $0 != .custom }) { a in
                        Button { theme.accent = a } label: {
                            Circle()
                                .fill(a.stops.0)
                                .frame(width: 34, height: 34)
                                .overlay { if theme.accent == a { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) } }
                                .overlay(Circle().strokeBorder(Color.primary.opacity(theme.accent == a ? 0.55 : 0), lineWidth: 1.5).padding(-5))
                                .frame(width: 46, height: 46)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(a.label)
                        .accessibilityAddTraits(theme.accent == a ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
                ColorPicker(selection: Binding(get: { custom }, set: { c in
                    // Only a colour you actually pick switches to Custom (not loading the page).
                    // The picker also echoes its colour back on redraw; only a real change counts.
                    let hex = c.hexString
                    guard hex != Color(hex: theme.customHex).hexString else { return }
                    custom = c
                    theme.customHex = hex
                    theme.accent = .custom
                }), supportsOpacity: false) {
                    HStack {
                        Text("Custom colour")
                        if theme.accent == .custom { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
            } header: { Text("Accent colour") } footer: {
                Text("Used for buttons, highlights, the briefing card, widgets and Live Activities.")
            }

            Section("Style") {
                Picker("Briefing card", selection: $theme.briefing) {
                    ForEach(BriefingStyle.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Tint backgrounds", isOn: $theme.tintedBackground)
            }

            #if os(iOS)
            iconSection
            #endif

            Section {
                Toggle("Briefing", isOn: $theme.showBriefing)
                Toggle("Schedule", isOn: $theme.showSchedule)
                Toggle("Wins this week", isOn: $theme.showWins)
                Toggle("Live updates", isOn: $theme.showUpdates)
                Picker("Open the app on", selection: $theme.startTab) {
                    Text("Today").tag("today")
                    Text("Deadlines").tag("deadlines")
                    Text("Week").tag("week")
                    Text("Workspace").tag("workspace")
                    Text("Map").tag("map")
                }
            } header: { Text("Today screen") } footer: {
                Text("Hidden sections are only hidden here; nothing is deleted.")
            }

            Section {
                Button("Reset to default look", role: .destructive) {
                    theme.reset()
                    #if os(iOS)
                    setIcon(nil)
                    #endif
                }
            }
        }
        .groupedForm()
        .navigationTitle("Appearance")
        .inlineTitle()
        .onAppear { custom = Color(hex: theme.customHex) }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            BriefingCardBody(title: "Midterm review this morning", summary: "Light afternoon: good time to study.", updated: "Updated just now")
            HStack(spacing: 10) {
                Label("Get me home", systemImage: "house.fill").font(.subheadline.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundStyle(.white).background(theme.accentColor, in: Capsule())
                Label("Focus", systemImage: "scope").font(.subheadline)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundStyle(theme.accentColor).background(theme.accentColor.opacity(0.14), in: Capsule())
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(theme.accentColor)
            }
        }
        .padding(.vertical, 4)
    }

    #if os(iOS)
    private static let icons: [(name: String?, accent: ThemeAccent)] = [
        (nil, .red), ("AppIcon-Clay", .clay), ("AppIcon-Orange", .orange), ("AppIcon-Pink", .pink), ("AppIcon-Purple", .purple),
        ("AppIcon-Indigo", .indigo), ("AppIcon-Blue", .blue), ("AppIcon-Teal", .teal), ("AppIcon-Green", .green),
        ("AppIcon-Graphite", .graphite),
    ]

    private var iconSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 14)], spacing: 14) {
                ForEach(Self.icons, id: \.accent) { item in
                    Button { setIcon(item.name) } label: {
                        Image("IconPreview-\(item.accent.label)")
                            .resizable().frame(width: 58, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.primary.opacity(icon == item.name ? 0.6 : 0), lineWidth: 2.5).padding(-4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.accent.label) icon")
                }
            }
            .padding(.vertical, 6)
            if let match = Self.icons.first(where: { $0.accent == theme.accent }), match.name != icon {
                Button("Match icon to accent colour") { setIcon(match.name) }
            }
            if let e = iconError { Text(e).font(.footnote).foregroundStyle(.red) }
        } header: { Text("App icon") }
    }

    private func setIcon(_ name: String?) {
        guard UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != name else { return }
        UIApplication.shared.setAlternateIconName(name) { error in
            Task { @MainActor in
                iconError = error.map { "Couldn't change the icon: \($0.localizedDescription)" }
                icon = UIApplication.shared.alternateIconName
            }
        }
    }
    #endif
}

/// The briefing card's look, shared by Today and the Appearance preview.
/// Paper: a page with an accent rule. Wash: a soft tint of the accent. Solid: the accent itself.
struct BriefingCardBody: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var summary: String?
    var updated: String?

    var body: some View {
        let style = theme.briefing
        let onColor = style == .solid
        let accent = theme.accentColor
        HStack(alignment: .top, spacing: 14) {
            if style == .subtle {
                RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 3)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("TODAY'S BRIEFING")
                    .font(.system(size: 11, weight: .semibold, design: Theme.design))
                    .tracking(1.2)
                    .foregroundStyle(onColor ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(accent))
                Text(title)
                    .font(.system(size: 21, weight: .medium, design: Theme.design))
                    .foregroundStyle(onColor ? .white : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary {
                    Text(summary)
                        .font(.system(.callout, design: Theme.design))
                        .lineSpacing(3)
                        .foregroundStyle(onColor ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(Color.primary.opacity(0.78)))
                }
                if let updated {
                    Text(updated)
                        .font(.system(.caption, design: Theme.design).italic())
                        .foregroundStyle(onColor ? AnyShapeStyle(.white.opacity(0.65)) : AnyShapeStyle(Color.pencil))
                        .padding(.top, 2)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            switch style {
            case .subtle:
                shape.fill(Color.cardBackground).overlay(shape.strokeBorder(Color.rule, lineWidth: 0.75))
            case .gradient:
                shape.fill(Color.cardBackground)
                    .overlay(shape.fill(LinearGradient(colors: [accent.opacity(0.16), accent.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .overlay(shape.strokeBorder(accent.opacity(0.25), lineWidth: 0.75))
            case .solid:
                shape.fill(accent)
            }
        }
    }
}

extension Color {
    /// "RRGGBB" (sRGB) for storing a picked colour.
    var hexString: String {
        let r = resolve(in: EnvironmentValues())
        func c(_ v: Float) -> Int { max(0, min(255, Int((v * 255).rounded()))) }
        return String(format: "%02X%02X%02X", c(r.red), c(r.green), c(r.blue))
    }
}

