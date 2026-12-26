import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The few things that differ between the iPhone and Mac apps, so the screens can be shared.
@MainActor
enum Platform {
    /// "iPhone" or "Mac", for text like "Unpair this iPhone".
    static var kind: String {
        #if os(iOS)
        "iPhone"
        #else
        "Mac"
        #endif
    }

    static var deviceName: String {
        #if os(iOS)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    static func open(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    static func openNotificationSettings() {
        #if os(iOS)
        open(URL(string: UIApplication.openNotificationSettingsURLString)!)
        #else
        open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        #endif
    }

    /// True while the app is on screen. iOS only lets an app start a Live Activity then.
    static var isForeground: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        true
        #endif
    }

    /// An SF Symbol this system knows, or the fallback (your agent may name a newer or misspelled one).
    static func symbolName(_ name: String?, fallback: String = "light.beacon.max.fill") -> String {
        guard let name, !name.isEmpty else { return fallback }
        #if os(iOS)
        return UIImage(systemName: name) != nil ? name : fallback
        #else
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : fallback
        #endif
    }

    /// Light / Dark / System for every window at once, including open sheets like Settings
    /// (SwiftUI's preferredColorScheme only reaches them after they close).
    static func applyAppearance(_ a: ThemeAppearance) {
        #if os(iOS)
        let style: UIUserInterfaceStyle = a == .light ? .light : a == .dark ? .dark : .unspecified
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows {
                w.overrideUserInterfaceStyle = style
                // Sheets carry their own setting from when they opened; update each one that's showing.
                var vc = w.rootViewController
                while let v = vc {
                    v.overrideUserInterfaceStyle = style
                    vc = v.presentedViewController
                }
            }
        }
        #else
        NSApp.appearance = a == .light ? NSAppearance(named: .aqua) : a == .dark ? NSAppearance(named: .darkAqua) : nil
        #endif
    }

    /// A SwiftUI image from downloaded bytes (for previews).
    static func image(from data: Data) -> Image? {
        #if os(iOS)
        UIImage(data: data).map { Image(uiImage: $0) }
        #else
        NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }

    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    static func tap() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

/// The "notebook" palette: warm paper pages, soft white sheets and thin pencil rules.
extension Color {
    /// A colour with a light and a dark version (0–255 RGB).
    static func paper(_ light: (Double, Double, Double), _ dark: (Double, Double, Double)) -> Color {
        #if os(iOS)
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: dark.0 / 255, green: dark.1 / 255, blue: dark.2 / 255, alpha: 1)
            : UIColor(red: light.0 / 255, green: light.1 / 255, blue: light.2 / 255, alpha: 1) })
        #else
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: dark.0 / 255, green: dark.1 / 255, blue: dark.2 / 255, alpha: 1)
            : NSColor(red: light.0 / 255, green: light.1 / 255, blue: light.2 / 255, alpha: 1) })
        #endif
    }

    // Modern: cool neutral surfaces with real contrast between page and card. Notebook: warm paper.
    private static var nb: Bool { Theme.notebookStyle }

    /// The page.
    static var groupedBackground: Color { nb ? paper((245, 243, 236), (31, 30, 29)) : paper((242, 246, 247), (5, 16, 21)) }
    /// A card on the page.
    static var cardBackground: Color { nb ? paper((252, 251, 248), (41, 40, 38)) : paper((255, 255, 255), (12, 29, 35)) }
    /// Inset fields and chips.
    static var fieldBackground: Color { nb ? paper((237, 233, 223), (52, 50, 47)) : paper((231, 238, 240), (21, 42, 49)) }
    /// Hairline borders and dividers.
    static var rule: Color { nb ? paper((226, 220, 207), (62, 60, 56)) : paper((221, 230, 233), (29, 52, 60)) }
    /// Secondary text.
    static var pencil: Color { nb ? paper((115, 110, 100), (165, 160, 150)) : paper((92, 110, 118), (134, 160, 168)) }
}

extension View {
    /// A sheet of paper: soft fill, thin rule, gentle corners. The building block of every card.
    func paperCard(radius: CGFloat = 12) -> some View {
        modifier(CardSurface(radius: radius))
    }

    /// The app's type: SF Pro in Modern, New York serif in Notebook.
    func notebookType() -> some View { fontDesign(Theme.design) }
}

/// Modern cards float a little (soft shadow, larger corners); Notebook cards are flat paper with a pencil rule.
private struct CardSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let r = Theme.notebookStyle ? radius : radius + 8
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        if Theme.notebookStyle {
            content.background(Color.cardBackground, in: shape).overlay(shape.strokeBorder(Color.rule, lineWidth: 0.75))
        } else {
            // Calm: no outlines; a card is just a lighter surface with a whisper of depth.
            content
                .background(Color.cardBackground, in: shape)
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.045), radius: 16, y: 6)
        }
    }
}

/// A list with Fyrvakt's own row colour.
struct FyrList<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        List { content.listRowBackground(Color.cardBackground) }
    }
}

/// A grouped form with Fyrvakt's own row colour, so settings screens match the rest of the app.
struct FyrForm<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Form { content.listRowBackground(Color.cardBackground) }
    }
}

extension View {
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    func hiddenNavBar() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    func allCaps() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.characters)
        #else
        self
        #endif
    }

    func addressField() -> some View {
        #if os(iOS)
        textContentType(.fullStreetAddress)
        #else
        self
        #endif
    }

    func placeSearch(text: Binding<String>, prompt: String) -> some View {
        #if os(iOS)
        searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        #else
        searchable(text: text, placement: .toolbar, prompt: prompt)
        #endif
    }

    /// Mac sheets need a size; iPhone sheets snap to half / full height.
    func sheetSize() -> some View {
        #if os(iOS)
        presentationDetents([.medium, .large])
        #else
        frame(minWidth: 460, idealWidth: 500, minHeight: 520, idealHeight: 600)
        #endif
    }

    /// Grouped forms on paper, on both platforms.
    func groupedForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color.groupedBackground.ignoresSafeArea())
    }

    /// Lists on paper.
    func paperList() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.groupedBackground.ignoresSafeArea())
    }
}

#if os(iOS)
/// Serif type in the parts SwiftUI draws with UIKit (navigation titles, tab labels, segmented controls).
@MainActor
enum NotebookChrome {
    static func serif(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let d = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: d, size: size)
    }

    static func apply() {
        let nav = UINavigationBar.appearance()
        guard Theme.notebookStyle else {
            // Modern: the system's own type (SF Pro), bold large titles.
            nav.largeTitleTextAttributes = [.font: UIFont.systemFont(ofSize: 34, weight: .bold)]
            nav.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]
            UITabBarItem.appearance().setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 10, weight: .medium)], for: .normal)
            let seg = UISegmentedControl.appearance()
            seg.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 13, weight: .regular)], for: .normal)
            seg.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
            return
        }
        nav.largeTitleTextAttributes = [.font: serif(34, .medium)]
        nav.titleTextAttributes = [.font: serif(17, .semibold)]
        UITabBarItem.appearance().setTitleTextAttributes([.font: serif(10, .medium)], for: .normal)
        let seg = UISegmentedControl.appearance()
        seg.setTitleTextAttributes([.font: serif(13, .regular)], for: .normal)
        seg.setTitleTextAttributes([.font: serif(13, .semibold)], for: .selected)
    }
}
#endif
