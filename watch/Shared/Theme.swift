import SwiftUI

/// The look you pick in Settings → Appearance. Stored in the shared app-group defaults so the
/// widgets and Live Activities use the same colour as the app.
enum ThemeAccent: String, CaseIterable, Identifiable {
    case red, clay, orange, pink, purple, indigo, blue, teal, green, graphite, custom
    var id: Self { self }

    var label: String { self == .graphite ? "Graphite" : rawValue.capitalized }

    /// Start and end of the accent gradient (the first one is the accent itself).
    var stops: (Color, Color) {
        switch self {
        case .red, .custom: (Color(red: 0.906, green: 0.18, blue: 0.235), Color(red: 1, green: 0.42, blue: 0.24))
        case .clay: (Color(red: 0.79, green: 0.39, blue: 0.26), Color(red: 0.87, green: 0.56, blue: 0.42))
        case .orange: (Color(red: 0.95, green: 0.45, blue: 0.10), Color(red: 1, green: 0.70, blue: 0.25))
        case .pink: (Color(red: 0.90, green: 0.20, blue: 0.50), Color(red: 1, green: 0.45, blue: 0.62))
        case .purple: (Color(red: 0.52, green: 0.27, blue: 0.86), Color(red: 0.80, green: 0.42, blue: 0.96))
        case .indigo: (Color(red: 0.32, green: 0.32, blue: 0.86), Color(red: 0.52, green: 0.48, blue: 1))
        case .blue: (Color(red: 0.10, green: 0.45, blue: 0.95), Color(red: 0.25, green: 0.72, blue: 1))
        case .teal: (Color(red: 0.04, green: 0.58, blue: 0.62), Color(red: 0.20, green: 0.80, blue: 0.74))
        case .green: (Color(red: 0.12, green: 0.62, blue: 0.32), Color(red: 0.40, green: 0.80, blue: 0.40))
        case .graphite: (Color(red: 0.36, green: 0.38, blue: 0.43), Color(red: 0.56, green: 0.58, blue: 0.63))
        }
    }
}

enum ThemeAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

enum BriefingStyle: String, CaseIterable, Identifiable {
    case subtle, gradient, solid
    var id: Self { self }
    var label: String {
        switch self {
        case .subtle: "Paper"
        case .gradient: "Wash"
        case .solid: "Solid"
        }
    }
}

enum Theme {
    static var defaults: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }

    /// Fyrvakt's own teal, from the icon.
    static let brandHex = "1A8C9C"

    /// Once, at the rebrand: switch to the Fyrvakt teal. Your own choice afterwards sticks.
    static func adoptBrandOnce() {
        guard !defaults.bool(forKey: "fyrvaktBrand") else { return }
        defaults.set(true, forKey: "fyrvaktBrand")
        accentChoice = .custom
        customHex = brandHex
    }

    /// "Modern" (the default: SF Pro, neutral surfaces) or the original "Notebook" (serif type on warm paper).
    /// Read once and cached: it's checked on every colour and font, and only changes from Appearance.
    static var notebookStyle: Bool = defaults.bool(forKey: "notebookStyle") {
        didSet { defaults.set(notebookStyle, forKey: "notebookStyle") }
    }

    /// The type design for text that follows the style (serif only in Notebook).
    static var design: Font.Design { notebookStyle ? .serif : .default }

    static var accentChoice: ThemeAccent {
        get { ThemeAccent(rawValue: defaults.string(forKey: "themeAccent") ?? "") ?? .custom }
        set { defaults.set(newValue.rawValue, forKey: "themeAccent") }
    }

    /// "RRGGBB" for the custom colour.
    static var customHex: String {
        get { defaults.string(forKey: "themeCustom") ?? brandHex }
        set { defaults.set(newValue, forKey: "themeCustom") }
    }

    static var appearance: ThemeAppearance {
        get { ThemeAppearance(rawValue: defaults.string(forKey: "themeAppearance") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "themeAppearance") }
    }

    static var briefingStyle: BriefingStyle {
        get { BriefingStyle(rawValue: defaults.string(forKey: "themeBriefing") ?? "") ?? .subtle }
        set { defaults.set(newValue.rawValue, forKey: "themeBriefing") }
    }

    static var tintedBackground: Bool {
        get { defaults.bool(forKey: "themeTintedBackground") }
        set { defaults.set(newValue, forKey: "themeTintedBackground") }
    }

    static var accent: Color { accentChoice == .custom ? Color(hex: customHex) : accentChoice.stops.0 }

    static var gradient: [Color] {
        guard accentChoice == .custom else { return [accentChoice.stops.0, accentChoice.stops.1] }
        let c = Color(hex: customHex)
        return [c, c.opacity(0.72)]
    }
}

/// The colour your agent picked for a Live Activity: one of 13 system colour names or "#RRGGBB".
/// nil (no colour, or one we don't know) means "use the accent".
func agentColor(_ name: String?) -> Color? {
    guard let raw = name?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return nil }
    switch raw {
    case "red": return .red
    case "orange": return .orange
    case "yellow": return .yellow
    case "green": return .green
    case "mint": return .mint
    case "teal": return .teal
    case "cyan": return .cyan
    case "blue": return .blue
    case "indigo": return .indigo
    case "purple": return .purple
    case "pink": return .pink
    case "brown": return .brown
    case "gray", "grey": return .gray
    default:
        guard raw.hasPrefix("#"), raw.count == 7, raw.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return Color(hex: raw)
    }
}

/// sRGB relative luminance (0 black … 1 white) of an agent's "#RRGGBB" colour; nil for named colours.
/// Lets Live Activities keep text and icons readable when the agent picks a very dark or light colour.
func agentColorLuminance(_ name: String?) -> Double? {
    guard let raw = name?.trimmingCharacters(in: .whitespaces), raw.hasPrefix("#"), raw.count == 7,
          raw.dropFirst().allSatisfy(\.isHexDigit), let v = UInt32(raw.dropFirst(), radix: 16) else { return nil }
    func linear(_ c: UInt32) -> Double {
        let x = Double(c & 0xFF) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(v >> 16) + 0.7152 * linear(v >> 8) + 0.0722 * linear(v)
}

extension Color {
    init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xE72E3C
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
