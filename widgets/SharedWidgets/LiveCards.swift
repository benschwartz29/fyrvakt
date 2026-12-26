#if os(iOS)
import ActivityKit
import AppIntents
import SwiftUI

// The look of every Live Activity. Shared by the widget (Lock Screen and Dynamic Island) and by the
// app, which draws the same cards as a live preview while you build your own.
// Everything here is plain SwiftUI, so it works in both. Names start with "LA" to stay out of the app's way.

// MARK: - The data a card is drawn from

enum LALayout: String {
    case standard, hero, journey, steps, ring, stats
}

struct LACardModel {
    var kind: InstinctActivityAttributes.Kind
    var itemId: String
    var createdAt: Date
    var state: InstinctActivityAttributes.ContentState
    var isStale: Bool

    init(kind: InstinctActivityAttributes.Kind, itemId: String, createdAt: Date = .now, state: InstinctActivityAttributes.ContentState, isStale: Bool = false) {
        (self.kind, self.itemId, self.createdAt, self.state, self.isStale) = (kind, itemId, createdAt, state, isStale)
    }

    /// The layout actually drawn: one that's missing what it needs falls back to the standard card.
    var layout: LALayout {
        guard kind == .custom, let raw = state.layout, let l = LALayout(rawValue: raw) else { return .standard }
        switch l {
        case .ring: return state.progress == nil ? .standard : .ring
        case .steps: return (state.steps != nil && state.step != nil) ? .steps : .standard
        case .journey: return (state.progress != nil || state.target != nil) ? .journey : .standard
        case .stats: return (state.metrics?.isEmpty ?? true) ? .standard : .stats
        case .standard, .hero: return l
        }
    }

    /// The current stage's name: what you wrote in status, or the name from the list.
    var stepLabel: String? {
        if let s = state.status, !s.isEmpty { return s }
        guard let n = state.stepNames, let i = state.step, n.indices.contains(i - 1) else { return nil }
        return n[i - 1]
    }

    /// The stage after this one, when stages have names.
    var nextStepLabel: String? {
        guard let n = state.stepNames, let i = state.step, n.indices.contains(i) else { return nil }
        return n[i]
    }

    var isAgent: Bool { kind == .custom }
    var style: String { state.style ?? "status" }
}

extension Color {
    /// Mixes toward black: a deep, rich card colour that still reads as the accent.
    func laDeep(_ amount: Double) -> Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        _ = UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        let keep = 1 - min(max(amount, 0), 1)
        return Color(red: r * keep, green: g * keep, blue: b * keep)
    }
}

// MARK: - Style: your choices, with paper as the base

/// A look ready to draw: the activity's own choices, then your default, then paper.
struct LAResolved {
    var look = LAStyle()
    /// The Lock Screen gives a card about 160 points: when the full card won't fit, it's drawn tighter
    /// (less padding, smaller big value, no note) rather than cropped by iOS.
    var squeeze = false

    init() {}
    init(_ state: InstinctActivityAttributes.ContentState) { look = (state.look ?? LAStyle()).over(.saved) }

    var design: Font.Design {
        switch look.font {
        case "system": .default
        case "rounded": .rounded
        case "mono": .monospaced
        default: .serif
        }
    }
    var padding: CGFloat { squeeze ? 10 : look.density == "compact" ? 11 : look.density == "roomy" ? 22 : 16 }
    /// How far in the margin line sits (the same in every spacing, so it lines up with the text).
    static let marginInset: CGFloat = 13
    var barScale: CGFloat { look.bar == "thin" ? 0.5 : look.bar == "thick" ? 1.6 : 1 }
    var pattern: String { look.pattern ?? "ruled" }
    var showsMargin: Bool { look.margin ?? true }
    var ink: Color? { look.inkHex.map { Color(hex: $0) } }
    var islandLeft: String { look.islandLeft ?? "icon" }
    var islandRight: String { look.islandRight ?? "value" }

    func valueSize(_ base: LASize) -> LASize {
        if squeeze { return base == .hero ? .xlarge : .medium }
        return switch (look.valueSize, base) {
        case ("small", .hero): .xlarge
        case ("small", .large): .medium
        case ("large", .large): .xlarge
        default: base
        }
    }

    /// The card's colour and whether it's a light or dark sheet (which sets the ink).
    func surface(_ l: LALook, _ scheme: ColorScheme) -> (color: Color, scheme: ColorScheme, tintedBackground: Bool) {
        let cream = Color(red: 0.988, green: 0.978, blue: 0.955), charcoal = Color(red: 0.16, green: 0.157, blue: 0.15)
        switch look.surface {
        case "cream": return (cream, .light, false)
        case "charcoal": return (charcoal, .dark, false)
        case "white": return (.white, .light, false)
        case "black": return (.black, .dark, false)
        case "deep": return (l.cardColor, .dark, true)
        case "bright": return (l.tint, l.lightTint ? .light : .dark, true)
        case "glass": return (.clear, scheme, false)
        case "custom":
            guard let hex = look.surfaceHex else { fallthrough }
            return (Color(hex: hex), LAResolved.luminance(hex) > 0.5 ? .light : .dark, false)
        default: return (scheme == .dark ? charcoal : cream, scheme, false)
        }
    }

    static func luminance(_ hex: String) -> Double {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        return (0.2126 * Double((v >> 16) & 0xFF) + 0.7152 * Double((v >> 8) & 0xFF) + 0.0722 * Double(v & 0xFF)) / 255
    }
}

private struct LAStyleKey: EnvironmentKey { static let defaultValue = LAResolved() }
extension EnvironmentValues {
    var laStyle: LAResolved {
        get { self[LAStyleKey.self] }
        set { self[LAStyleKey.self] = newValue }
    }
}

/// Text and line colour: your chosen ink, otherwise the system's for the sheet (white in the Dynamic Island).
struct LAInk: ShapeStyle {
    func resolve(in env: EnvironmentValues) -> Color { env.laStyle.ink ?? .primary }
}

// MARK: - Look: colours, icon and link

struct LALook {
    let kind: InstinctActivityAttributes.Kind
    let isAgent: Bool
    let tint: Color
    /// `tint`, or white when a very dark "#RRGGBB" would vanish on the always-black island and card.
    var islandTint: Color
    /// The accent on a dark card (the island can be set to plain white on its own).
    var cardTint: Color = .clear
    /// Light enough that a white glyph on it is unreadable.
    let lightTint: Bool
    let symbol: String
    let url: URL?

    init(_ m: LACardModel) {
        let s = m.state
        kind = m.kind
        isAgent = kind == .custom
        if isAgent {
            tint = agentColor(s.color) ?? Theme.accent
            let lum = agentColorLuminance(s.color)
            islandTint = (lum ?? 1) < 0.1 ? .white : tint // < ~3:1 on black
            lightTint = s.color == "yellow" || (lum ?? 0) > 0.5
            // The agent may name a symbol this iOS doesn't have yet.
            symbol = s.symbol.flatMap { UIImage(systemName: $0) == nil ? nil : $0 } ?? "light.beacon.max"
            let id = m.itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            url = URL(string: "instinct-widgets://activity/\(id)")
        } else {
            switch kind {
            case .leave: (tint, islandTint) = (.orange, Color(red: 1.0, green: 0.62, blue: 0.20))
            case .deadline: (tint, islandTint) = (.indigo, Color(red: 0.60, green: 0.60, blue: 1.0))
            case .ride: (tint, islandTint) = (.green, Color(red: 0.30, green: 0.85, blue: 0.45))
            case .custom, .compass: (tint, islandTint) = (Theme.accent, Theme.accent)
            }
            lightTint = false
            symbol = kind == .leave ? "figure.walk" : kind == .deadline ? "checklist" : kind == .ride ? "car.fill" : kind == .compass ? (s.symbol ?? "location.north.fill") : "light.beacon.max"
            url = URL(string: kind == .compass ? "instinct-widgets://map" : "instinct-widgets://open")
        }
        cardTint = islandTint
        if LAResolved(m.state).look.islandColor == "white" { islandTint = .white }
    }

    var cardColor: Color { tint.laDeep(0.86) }

    /// The island's bright colours can be pale, or even white, on a light card: use a readable one there.
    func onCard(_ scheme: ColorScheme) -> LALook {
        var l = self
        l.islandTint = scheme == .dark ? cardTint : lightTint ? tint.laDeep(0.35) : tint
        return l
    }
}

extension InstinctActivityAttributes.ContentState {
    var percent: String { "\(Int(((progress ?? 0) * 100).rounded()))%" }
}

// MARK: - Building blocks

enum LASize {
    case hero, xlarge, large, medium, small

    var fontSize: CGFloat {
        switch self {
        case .hero: 54
        case .xlarge: 36
        case .large: 28
        case .medium: 22
        case .small: 14
        }
    }

    var font: Font { .system(size: fontSize, weight: .semibold) }

    /// Fixed widths (sized for the widest reading) so a ticking timer never wraps or jumps around.
    func clockWidth(hours: Bool) -> CGFloat {
        switch self {
        case .hero: hours ? 230 : 160
        case .xlarge: hours ? 150 : 104
        case .large: hours ? 112 : 80
        case .medium: hours ? 88 : 62
        case .small: hours ? 54 : 40
        }
    }
}

/// A ticking time. Drawn by iOS itself, so it keeps counting with no updates.
struct LAClock: View {
    let range: ClosedRange<Date>
    let down: Bool
    let hours: Bool
    let size: LASize
    let tint: Color

    var body: some View {
        Text(timerInterval: range, countsDown: down, showsHours: true)
            .font(size.font)
            .monospacedDigit()
            .foregroundStyle(size == .small ? AnyShapeStyle(tint) : AnyShapeStyle(LAInk()))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(size == .hero ? .center : .trailing)
            .frame(width: size.clockWidth(hours: hours), alignment: size == .hero ? .center : .trailing)
    }
}

/// A short status. A soft capsule on the card; plain, wide-enough text in the compact island.
struct LAStatusPill: View {
    let text: String
    let tint: Color
    let size: LASize

    var body: some View {
        switch size {
        case .small:
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: 120, alignment: .trailing)
        case .hero:
            Text(text)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(LAInk())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        case .medium, .large, .xlarge:
            Text(text)
                .font(.system(size: size != .medium ? 15 : 13, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, size != .medium ? 12 : 9)
                .padding(.vertical, size != .medium ? 7 : 5)
                .background(tint.opacity(0.2), in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 0.75))
                .frame(maxWidth: size != .medium ? 170 : 130, alignment: .trailing)
        }
    }
}

/// Plain big text (a value you chose, or "2/4"). White on the card, tinted in the compact island.
struct LAPlainValue: View {
    let text: String
    let tint: Color
    let size: LASize

    var body: some View {
        Text(text)
            .font(size.font)
            .monospacedDigit()
            .foregroundStyle(size == .small ? AnyShapeStyle(tint) : AnyShapeStyle(LAInk()))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: size == .small ? 110 : size == .hero ? .infinity : 180, alignment: size == .hero ? .center : .trailing)
    }
}

/// The icon: a glossy rounded square in the activity's colour.
struct LABadge: View {
    @Environment(\.laStyle) private var style
    let look: LALook
    var size: CGFloat = 44

    var body: some View {
        switch style.look.icon {
        case "none": EmptyView()
        case "plain":
            Image(systemName: look.symbol)
                .font(.system(size: size * 0.6, weight: .semibold))
                .foregroundStyle(look.islandTint)
                .frame(width: size * 0.8, height: size)
        default:
            let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            Image(systemName: look.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(look.lightTint ? Color.black.opacity(0.82) : .white)
                .frame(width: size, height: size)
                .background(
                    LinearGradient(colors: [look.tint, look.tint.laDeep(look.lightTint ? 0.12 : 0.34)], startPoint: .top, endPoint: .bottom),
                    in: shape
                )
                .overlay(shape.strokeBorder(.white.opacity(0.24), lineWidth: 0.75))
        }
    }
}

struct LABar: View {
    @Environment(\.laStyle) private var style
    let value: Double
    let tint: Color
    var height: CGFloat = 8

    var body: some View {
        let height = height * style.barScale
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(LAInk().opacity(0.14))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.65), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, g.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

/// A ring: tiny in the compact Dynamic Island, large with a value inside on the "ring" card.
struct LARing: View {
    let value: Double
    let tint: Color
    var size: CGFloat = 18
    var lineWidth: CGFloat = 3
    var label: String?

    var body: some View {
        ZStack {
            Circle().stroke(LAInk().opacity(0.16), lineWidth: lineWidth)
            Circle().trim(from: 0, to: min(max(value, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let label {
                Text(label)
                    .font(.system(size: size * 0.27, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(LAInk())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(lineWidth + 4)
            }
        }
        .frame(width: size, height: size)
    }
}

struct LACaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.9)
            .foregroundStyle(LAInk().opacity(0.5))
    }
}

/// Segments for a job in stages: done ones soft, the current one bright, the rest faint.
struct LASegments: View {
    let current: Int
    let total: Int
    let tint: Color
    var height: CGFloat = 6
    @Environment(\.laStyle) private var style

    var body: some View {
        let height = height * style.barScale
        HStack(spacing: 4) {
            ForEach(1...max(total, 1), id: \.self) { i in
                Capsule()
                    .fill(i < current ? AnyShapeStyle(tint.opacity(0.55)) : i == current ? AnyShapeStyle(tint) : AnyShapeStyle(LAInk().opacity(0.16)))
                    .frame(height: height)
                    .shadow(color: i == current ? tint.opacity(0.55) : .clear, radius: 4)
            }
        }
    }
}

/// from ---●--- to. With `progress` the dot sits at that point; with only a target time, iOS draws a bar that fills by itself.
struct LAJourney: View {
    let model: LACardModel
    let look: LALook
    var compact = false

    var body: some View {
        let s = model.state
        HStack(spacing: 8) {
            if let from = s.fromLabel { endLabel(from, alignment: .leading) }
            track
            if let to = s.toLabel { endLabel(to, alignment: .trailing) }
        }
    }

    private func endLabel(_ text: String, alignment: Alignment) -> some View {
        Text(text)
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(LAInk().opacity(0.78))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: 82, alignment: alignment)
    }

    @ViewBuilder private var track: some View {
        let s = model.state
        if let p = s.progress {
            LAJourneyTrack(fraction: p, symbol: look.symbol, tint: look.islandTint)
        } else if let target = s.target {
            let start = min(s.startedAt ?? model.createdAt, target.addingTimeInterval(-60))
            ProgressView(timerInterval: start...target, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .progressViewStyle(.linear)
                .tint(look.islandTint)
        }
    }
}

struct LAJourneyTrack: View {
    let fraction: Double
    let symbol: String
    let tint: Color

    var body: some View {
        let f = min(max(fraction, 0), 1)
        GeometryReader { g in
            let x = (g.size.width - 22) * f
            ZStack(alignment: .leading) {
                Capsule().fill(LAInk().opacity(0.16)).frame(height: 4)
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.5), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: x + 11, height: 4)
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(tint, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.75))
                    .shadow(color: tint.opacity(0.6), radius: 4)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 22)
    }
}

/// Up to three small label/value tiles.
struct LATiles: View {
    let metrics: [LiveMetric]
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(metrics.prefix(3).enumerated()), id: \.offset) { _, m in
                VStack(alignment: .leading, spacing: 1) {
                    LACaption(text: m.label.uppercased()).lineLimit(1)
                    Text(m.value)
                        .font(.system(size: compact ? 16 : 19, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(LAInk())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, compact ? 6 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LAInk().opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(LAInk().opacity(0.1), lineWidth: 0.75))
            }
        }
    }
}

// MARK: - The live value (countdown, timer, percent, steps, your own text or a status)

struct LAValue: View {
    let model: LACardModel
    let look: LALook
    let size: LASize

    /// False when this card has no big value to show (a stats card with no clock, for instance).
    static func hasValue(_ m: LACardModel) -> Bool {
        guard m.isAgent else { return true }
        if m.layout == .stats { return m.state.valueText != nil || ["countdown", "timer", "progress"].contains(m.style) }
        return true
    }

    var body: some View {
        let s = model.state
        if look.isAgent {
            if let text = s.valueText, !text.isEmpty {
                LAPlainValue(text: text, tint: look.islandTint, size: size)
            } else if model.layout == .steps, let step = s.step, let steps = s.steps {
                LAPlainValue(text: "\(step)/\(steps)", tint: look.islandTint, size: size)
            } else {
                switch model.style {
                case "countdown":
                    if let target = s.target, !model.isStale, target > .now {
                        LAClock(range: Date.now...target, down: true, hours: target.timeIntervalSinceNow >= 3600, size: size, tint: look.islandTint)
                    } else {
                        LAStatusPill(text: s.status ?? "Now", tint: look.islandTint, size: size)
                    }
                case "timer":
                    let start = s.startedAt ?? s.updatedAt
                    // Count up far past any real end: started_at can be backdated up to 8h and the activity then runs up to 8h more.
                    LAClock(range: start...start.addingTimeInterval(24 * 3600), down: false, hours: true, size: size, tint: look.islandTint)
                case "progress":
                    if size == .small {
                        LARing(value: s.progress ?? 0, tint: look.islandTint)
                    } else {
                        LAPlainValue(text: s.percent, tint: look.islandTint, size: size)
                    }
                default:
                    LAStatusPill(text: s.status ?? "", tint: look.islandTint, size: size)
                }
            }
        } else if let target = s.target {
            if model.isStale || target <= .now {
                LAStatusPill(text: look.kind == .leave ? "Leave now" : "Due now", tint: Color(red: 1.0, green: 0.42, blue: 0.40), size: size)
            } else {
                LAClock(range: Date.now...target, down: true, hours: target.timeIntervalSinceNow >= 3600, size: size, tint: look.islandTint)
            }
        } else if look.kind == .ride {
            if size == .small {
                Image(systemName: "house.fill").foregroundStyle(look.islandTint)
            } else {
                LAStatusPill(text: s.status ?? "On it", tint: look.islandTint, size: size)
            }
        } else {
            LAStatusPill(text: s.status ?? "", tint: look.islandTint, size: size)
        }
    }

    /// The small label under the big number on the card.
    static func caption(_ m: LACardModel, _ look: LALook) -> String? {
        let s = m.state
        if look.isAgent {
            if s.valueText != nil { return nil }
            if m.layout == .steps { return "STEP" }
            switch m.style {
            case "countdown": if let t = s.target, !m.isStale, t > .now { return "TIME LEFT" }
            case "timer": return "ELAPSED"
            default: break
            }
            return nil
        }
        if let t = s.target, !m.isStale, t > .now { return look.kind == .leave ? "UNTIL YOU GO" : "UNTIL DUE" }
        return nil
    }
}

/// Small line above the title for the built-in kinds ("LEAVE BY 1:27 PM").
func laKicker(_ m: LACardModel) -> String? {
    let s = m.state
    func time() -> String { s.target?.formatted(date: .omitted, time: .shortened) ?? "" }
    switch m.kind {
    case .leave: return m.isStale ? "TIME TO GO" : "LEAVE BY \(time())"
    case .deadline: return m.isStale ? "DEADLINE" : "DUE \(time())"
    case .ride: return (s.status ?? "Get me home").uppercased()
    case .custom: return nil
    case .compass: return s.arrived == true ? "YOU'RE HERE" : "POINTING THE WAY"
    }
}

// MARK: - Buttons (built-in kinds)

struct LADoneButton: View {
    let id: String
    let tint: Color

    var body: some View {
        Button(intent: CompleteTodoIntent(todoId: id)) {
            Label("Done", systemImage: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct LACloseButton: View {
    var body: some View {
        Button(intent: EndActivitiesIntent()) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(LAInk().opacity(0.85))
                .frame(width: 30, height: 30)
                .background(LAInk().opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }
}

// MARK: - The card body, by layout

/// What goes inside the Lock Screen card (the widget adds the background and tap link; the app's preview adds its own).
struct LACardBody: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.laStyle) private var style
    let model: LACardModel

    var body: some View {
        let look = LALook(model).onCard(scheme)
        if model.kind == .compass {
            LACompassCard(model: model, look: look)
        } else {
            layoutBody(look)
        }
    }

    @ViewBuilder private func layoutBody(_ look: LALook) -> some View {
        switch model.layout {
        case .standard: standard(look)
        case .hero: hero(look)
        case .journey: journey(look)
        case .steps: steps(look)
        case .ring: ring(look)
        case .stats: stats(look)
        }
    }

    // The all-rounder, and the only one the built-in countdowns (leave, deadline, ride) use.
    private func standard(_ look: LALook) -> some View {
        let s = model.state
        let isProgress = look.isAgent && model.style == "progress"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                LABadge(look: look)
                titleBlock(look, ride: look.kind == .ride)
                Spacer(minLength: 8)
                if look.kind != .ride {
                    VStack(alignment: .trailing, spacing: 3) {
                        LAValue(model: model, look: look, size: style.valueSize(.large))
                        if let c = LAValue.caption(model, look) { LACaption(text: c) }
                        if look.kind == .deadline { LADoneButton(id: model.itemId, tint: look.tint).padding(.top, 5) }
                    }
                } else {
                    LACloseButton()
                }
            }
            if isProgress { LABar(value: s.progress ?? 0, tint: look.islandTint) }
            if look.isAgent, let note = s.note { noteText(note) }
        }
    }

    // One big centred value.
    private func hero(_ look: LALook) -> some View {
        let s = model.state
        return VStack(spacing: style.squeeze ? 2 : 6) {
            HStack(spacing: 8) {
                LABadge(look: look, size: style.squeeze ? 22 : 28)
                Text(s.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LAInk().opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            LAValue(model: model, look: look, size: style.valueSize(.hero))
                .frame(maxWidth: .infinity)
            if let c = LAValue.caption(model, look) { LACaption(text: c) }
            if let sub = s.subtitle {
                Text(sub).font(.system(size: 13)).foregroundStyle(LAInk().opacity(0.62)).lineLimit(1)
            }
            if let note = s.note { noteText(note) }
        }
        .frame(maxWidth: .infinity)
    }

    // from → to, with a dot along a line.
    private func journey(_ look: LALook) -> some View {
        let s = model.state
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                LABadge(look: look, size: 40)
                titleBlock(look)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    LAValue(model: model, look: look, size: style.valueSize(.large))
                    if let c = LAValue.caption(model, look) { LACaption(text: c) }
                }
            }
            LAJourney(model: model, look: look)
            if model.style != "status", let status = s.status, !status.isEmpty {
                Text(status).font(.system(size: 13, weight: .medium)).foregroundStyle(LAInk().opacity(0.7)).lineLimit(1)
            }
            if let note = s.note { noteText(note) }
        }
    }

    // A job in stages.
    private func steps(_ look: LALook) -> some View {
        let s = model.state
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                LABadge(look: look)
                titleBlock(look)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    LAValue(model: model, look: look, size: style.valueSize(.large))
                    if let c = LAValue.caption(model, look) { LACaption(text: c) }
                }
            }
            LASegments(current: s.step ?? 1, total: s.steps ?? 1, tint: look.islandTint)
            HStack(alignment: .firstTextBaseline) {
                if let now = model.stepLabel {
                    Text(now).font(.system(size: 14, weight: .medium)).foregroundStyle(LAInk().opacity(0.85)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let next = model.nextStepLabel {
                    Text("Next: \(next)").font(.system(size: 12).italic()).foregroundStyle(LAInk().opacity(0.5)).lineLimit(1)
                }
            }
            if let note = s.note { noteText(note) }
        }
    }

    // A gauge with the value inside.
    private func ring(_ look: LALook) -> some View {
        let s = model.state
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                LARing(value: s.progress ?? 0, tint: look.islandTint, size: 76, lineWidth: 8, label: s.valueText ?? s.percent)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: look.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(look.islandTint)
                        if let k = s.status, !k.isEmpty { Text(k.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.7).foregroundStyle(look.islandTint).lineLimit(1) }
                    }
                    Text(s.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(LAInk()).lineLimit(2)
                    if let sub = s.subtitle {
                        Text(sub).font(.system(size: 13)).foregroundStyle(LAInk().opacity(0.62)).lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            if let note = s.note { noteText(note) }
        }
    }

    // A title with a few numbers.
    private func stats(_ look: LALook) -> some View {
        let s = model.state
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                LABadge(look: look)
                titleBlock(look)
                Spacer(minLength: 8)
                if LAValue.hasValue(model) {
                    VStack(alignment: .trailing, spacing: 3) {
                        LAValue(model: model, look: look, size: style.valueSize(.large))
                        if let c = LAValue.caption(model, look) { LACaption(text: c) }
                    }
                }
            }
            LATiles(metrics: s.metrics ?? [])
            if model.style == "progress" { LABar(value: s.progress ?? 0, tint: look.islandTint) }
            if let note = s.note { noteText(note) }
        }
    }

    private func titleBlock(_ look: LALook, ride: Bool = false) -> some View {
        let s = model.state
        return VStack(alignment: .leading, spacing: 2) {
            if let k = laKicker(model) {
                Text(k).font(.system(size: 11, weight: .semibold)).tracking(0.7).foregroundStyle(look.islandTint).lineLimit(1)
            }
            Text(s.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(LAInk()).lineLimit(1)
            if ride, let note = s.note {
                Text(note).font(.system(size: 13)).foregroundStyle(LAInk().opacity(0.62)).lineLimit(2)
            } else if let sub = s.subtitle {
                Text(sub).font(.system(size: 13)).foregroundStyle(LAInk().opacity(0.62)).lineLimit(1)
            }
        }
        .layoutPriority(1)
    }

    @ViewBuilder private func noteText(_ note: String) -> some View {
        if !style.squeeze { noteLine(note) }
    }

    private func noteLine(_ note: String) -> some View {
        Text(note).font(.system(size: 12)).foregroundStyle(LAInk().opacity(0.62)).lineLimit(2)
    }
}

// MARK: - The app's preview (a Lock Screen card and the Dynamic Island, as they'll look)

/// The card for a given Lock Screen appearance: the same view on the Lock Screen, on Today and in the preview.
/// Colours are chosen here from `scheme` rather than left to a dynamic colour, because a Live Activity is
/// archived and redrawn by the system, where dynamic colours and Canvas aren't dependable.
struct LACardContent: View {
    let model: LACardModel
    let scheme: ColorScheme

    var body: some View {
        let style = LAResolved(model.state)
        let look = LALook(model)
        let surface = style.surface(look, scheme)
        // Tallest first; the Lock Screen's height limit picks the first that fits (in the app there's no limit).
        ViewThatFits(in: .vertical) {
            content(style, surface.scheme)
            content({ var s = style; s.squeeze = true; return s }(), surface.scheme)
        }
        // The sheet (colour, pattern, frame, margin) fills the whole card iOS draws, which can be taller
        // than the content; the content sits centred on it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LASurface(style: style, tint: look.tint, marginTint: surface.tintedBackground ? nil : look.tint, color: surface.color)
                .environment(\.laStyle, style)
                .environment(\.colorScheme, surface.scheme)
        )
    }

    private func content(_ style: LAResolved, _ scheme: ColorScheme) -> some View {
        LACardBody(model: model)
            .padding(.vertical, style.padding)
            // The margin line stays where the sheet draws it, whichever version fits.
            .padding(.leading, style.showsMargin ? LAResolved.marginInset + 13 : style.padding)
            .padding(.trailing, style.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.laStyle, style)
            .environment(\.colorScheme, scheme)
            .fontDesign(style.design)
    }
}

/// The Lock Screen card on its own: used on Today and in the preview.
struct LACardSurface: View {
    @Environment(\.colorScheme) private var scheme
    let model: LACardModel

    var body: some View {
        LACardContent(model: model, scheme: scheme)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// The sheet behind a card: its colour, pattern, margin line, wash and border.
struct LASurface: View {
    let style: LAResolved
    let tint: Color
    /// nil when the card itself is the accent colour, so the line uses ink instead.
    let marginTint: Color?
    let color: Color

    var body: some View {
        ZStack(alignment: .leading) {
            color
            if style.look.wash == true {
                LinearGradient(colors: [tint.opacity(0.24), tint.opacity(0)], startPoint: .topLeading, endPoint: .center)
            }
            switch style.pattern {
            case "plain": EmptyView()
            case "dots": LAPattern(kind: "dots").fill(LAInk().opacity(0.16))
            default: LAPattern(kind: style.pattern).stroke(LAInk().opacity(0.1), lineWidth: 0.5)
            }
            if style.showsMargin {
                Group {
                    if let marginTint { Rectangle().fill(marginTint) } else { Rectangle().fill(LAInk().opacity(0.5)) }
                }
                .frame(width: 2.5)
                .padding(.leading, LAResolved.marginInset)
            }
            if style.look.border == true {
                // Inset by the same amount all round, with corners that follow the card's (about 24 points).
                RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(LAInk().opacity(0.25), lineWidth: 1).padding(5)
            }
        }
    }
}

/// Ruled lines, a grid or dots. A Shape, because Live Activities draw these reliably.
struct LAPattern: Shape {
    let kind: String

    func path(in r: CGRect) -> Path {
        var p = Path()
        switch kind {
        case "dots":
            for y in stride(from: 8, to: r.height, by: 14) {
                for x in stride(from: 8, to: r.width, by: 14) { p.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6)) }
            }
        case "grid":
            for y in stride(from: 16, to: r.height, by: 16) { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: r.width, y: y)) }
            for x in stride(from: 16, to: r.width, by: 16) { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: r.height)) }
        default:
            for y in stride(from: 28, to: r.height, by: 24) { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: r.width, y: y)) }
        }
        return p
    }
}

struct LACardPreview: View {
    let model: LACardModel

    var body: some View {
        let look = LALook(model)
        let style = LAResolved(model.state)
        VStack(spacing: 12) {
            LACardSurface(model: model)
            // The compact Dynamic Island.
            HStack(spacing: 0) {
                LAIslandSlot(slot: style.islandLeft, model: model, look: look)
                Spacer(minLength: 54)
                LAIslandSlot(slot: style.islandRight, model: model, look: look)
            }
            .padding(.horizontal, 14)
            .frame(width: 190, height: 36)
            .background(.black, in: Capsule())
            .environment(\.colorScheme, .dark)
            .fontDesign(style.design)
        }
    }
}

/// One side of the compact Dynamic Island, as chosen in the look.
struct LAIslandSlot: View {
    let slot: String
    let model: LACardModel
    let look: LALook

    var body: some View {
        switch slot {
        case "none": Color.clear.frame(width: 1, height: 1)
        case "value": LACompactValue(model: model, look: look)
        case "progress" where model.state.progress != nil: LARing(value: model.state.progress ?? 0, tint: look.islandTint)
        case "progress": LACompactValue(model: model, look: look) // nothing to measure: the value is the next best thing
        default:
            Image(systemName: look.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(look.islandTint)
        }
    }
}

/// What the compact Dynamic Island shows on its trailing side.
struct LACompactValue: View {
    let model: LACardModel
    let look: LALook

    var body: some View {
        let s = model.state
        if model.kind == .compass {
            Text(s.arrived == true ? "Here" : s.distance.map(LACompass.distance) ?? "…")
                .font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(look.islandTint)
                .lineLimit(1).minimumScaleFactor(0.7)
        } else {
        switch model.layout {
        case .ring: LARing(value: s.progress ?? 0, tint: look.islandTint)
        case .stats where !LAValue.hasValue(model):
            Text(s.metrics?.first?.value ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(look.islandTint)
        case .journey where s.progress != nil && model.style != "countdown": LARing(value: s.progress ?? 0, tint: look.islandTint)
        default: LAValue(model: model, look: look, size: .small)
        }
        }
    }
}

// MARK: - Compass ("Point the way")

enum LACompass {
    /// "0.4 mi", "350 ft", "1.2 km", "80 m".
    static func distance(_ meters: Double) -> String {
        let miles = Locale.current.measurementSystem != .metric
        if miles {
            let ft = meters * 3.281
            if ft < 700 { return "\(max(10, Int((ft / 10).rounded()) * 10)) ft" }
            let mi = meters / 1609.34
            return mi < 10 ? String(format: "%.1f mi", mi) : "\(Int(mi.rounded())) mi"
        }
        if meters < 950 { return "\(max(5, Int((meters / 5).rounded()) * 5)) m" }
        let km = meters / 1000
        return km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km"
    }

    /// Plain words for the arrow: "Straight ahead", "Bear right", "Northeast"…
    static func words(_ arrow: Double?, reference: String?, arrived: Bool) -> String {
        if arrived { return "You're here" }
        guard let a = arrow else { return "Finding you…" }
        let d = (a.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        if reference == "north" {
            let names = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
            return "Head " + names[Int(((d + 22.5) / 45).rounded(.down)) % 8].lowercased()
        }
        switch d {
        case ..<20, 340...: return "Straight ahead"
        case 20..<60: return "Bear right"
        case 60..<130: return "Turn right"
        case 130..<230: return "Behind you"
        case 230..<300: return "Turn left"
        default: return "Bear left"
        }
    }

    static func referenceNote(_ reference: String?) -> String {
        switch reference {
        case "heading": "Arrow follows where your phone points"
        case "course": "Arrow follows the way you're walking"
        default: "Start walking and the arrow turns with you"
        }
    }
}

/// The arrow on its own (for the compact and minimal Dynamic Island).
struct LACompassArrow: View {
    let arrow: Double?
    let tint: Color
    var size: CGFloat = 14
    var arrived = false

    var body: some View {
        Image(systemName: arrived ? "checkmark.circle.fill" : "location.north.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(tint)
            .rotationEffect(.degrees(arrived ? 0 : arrow ?? 0))
            .opacity(arrow == nil && !arrived ? 0.45 : 1)
    }
}

/// A small dial: tick marks, an "N" when the arrow is relative to north, and the arrow.
struct LACompassDial: View {
    let arrow: Double?
    let reference: String?
    let tint: Color
    var size: CGFloat = 76
    var arrived = false

    var body: some View {
        ZStack {
            Circle().fill(LAInk().opacity(0.06))
            Circle().strokeBorder(LAInk().opacity(0.16), lineWidth: 1)
            ForEach(0..<12, id: \.self) { i in
                Capsule()
                    .fill(LAInk().opacity(i % 3 == 0 ? 0.42 : 0.18))
                    .frame(width: 1.5, height: i % 3 == 0 ? size * 0.09 : size * 0.05)
                    .offset(y: -size * 0.41)
                    .rotationEffect(.degrees(Double(i) * 30))
            }
            if reference == "north" && !arrived {
                Text("N").font(.system(size: size * 0.13, weight: .bold)).foregroundStyle(LAInk().opacity(0.7))
                    .offset(y: -size * 0.28)
            }
            if arrived {
                Image(systemName: "checkmark").font(.system(size: size * 0.34, weight: .bold)).foregroundStyle(tint)
            } else {
                Image(systemName: "location.north.fill")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(LinearGradient(colors: [tint, tint.laDeep(0.25)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: tint.opacity(0.6), radius: 6)
                    .rotationEffect(.degrees(arrow ?? 0))
                    .opacity(arrow == nil ? 0.4 : 1)
            }
        }
        .frame(width: size, height: size)
    }
}

/// End button on the compass card (ends the Live Activity; the app notices and stops tracking).
struct LACompassStopButton: View {
    var body: some View {
        Button(intent: StopCompassIntent()) {
            Text("End")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LAInk())
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(LAInk().opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The Lock Screen card for "Point the way".
struct LACompassCard: View {
    let model: LACardModel
    let look: LALook

    var body: some View {
        let s = model.state
        let arrived = s.arrived == true
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                LACompassDial(arrow: s.arrow, reference: s.reference, tint: look.islandTint, arrived: arrived)
                VStack(alignment: .leading, spacing: 2) {
                    if let k = laKicker(model) {
                        Text(k).font(.system(size: 11, weight: .semibold)).tracking(0.7).foregroundStyle(look.islandTint).lineLimit(1)
                    }
                    Text(s.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(LAInk()).lineLimit(1)
                    Text(arrived ? "Arrived \(s.updatedAt.formatted(date: .omitted, time: .shortened))" : LACompass.words(s.arrow, reference: s.reference, arrived: false))
                        .font(.system(size: 14)).foregroundStyle(LAInk().opacity(0.75)).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 6)
                if !arrived {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(s.distance.map(LACompass.distance) ?? "…")
                            .font(.system(size: 26, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(LAInk()).lineLimit(1).minimumScaleFactor(0.6)
                        LACaption(text: "TO GO")
                    }
                }
            }
            HStack {
                Text(model.isStale ? "Paused. Open Fyrvakt to keep pointing the way" : arrived ? (s.subtitle ?? "Arrived") : LACompass.referenceNote(s.reference))
                    .font(.system(size: 12)).foregroundStyle(LAInk().opacity(0.55)).lineLimit(1)
                Spacer(minLength: 6)
                if !arrived { LACompassStopButton() }
            }
        }
    }
}
#endif
