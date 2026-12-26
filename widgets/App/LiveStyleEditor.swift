#if os(iOS)
import SwiftUI
import UIKit

/// Everything about how a Live Activity looks. Used for one activity (in the builder) and for your
/// default look (in Settings). "Default" leaves a choice unset, so it follows the level below it.
struct LiveStyleEditor: View {
    @Binding var look: LAStyle
    /// What the card shows while you choose.
    let sample: (LAStyle) -> LACardModel
    /// True in Settings: unset choices fall back to paper. False in the builder: to your default look.
    var isDefaultLook = false

    private var fallback: String { isDefaultLook ? "Standard" : "My default" }

    var body: some View {
        FyrForm {
            Section {
                LACardPreview(model: sample(look))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            } header: { Text("Preview") }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            Section("Paper") {
                choice("Background", $look.surface, [("paper", "Paper (matches Lock Screen)"), ("cream", "Cream"), ("charcoal", "Charcoal"), ("white", "White"), ("black", "Black"), ("deep", "Deep colour"), ("bright", "Bright colour"), ("glass", "Glass"), ("custom", "Custom colour")])
                if look.surface == "custom" {
                    ColorPicker("Background colour", selection: hexBinding($look.surfaceHex, fallback: "#F5EFE0"), supportsOpacity: false)
                }
                choice("Pattern", $look.pattern, [("ruled", "Ruled lines"), ("grid", "Graph paper"), ("dots", "Dot grid"), ("plain", "Plain")])
                flag("Margin line", $look.margin)
                flag("Colour wash", $look.wash)
                flag("Frame", $look.border)
            }
            Section("Text") {
                choice("Font", $look.font, [("serif", "Serif"), ("system", "System"), ("rounded", "Rounded"), ("mono", "Typewriter")])
                choice("Big value", $look.valueSize, [("small", "Small"), ("regular", "Regular"), ("large", "Large")])
                Toggle("Custom text colour", isOn: Binding(get: { look.inkHex != nil }, set: { look.inkHex = $0 ? "#2B2926" : nil }))
                if look.inkHex != nil {
                    ColorPicker("Text colour", selection: hexBinding($look.inkHex, fallback: "#2B2926"), supportsOpacity: false)
                }
            }
            Section("Layout") {
                choice("Spacing", $look.density, [("compact", "Compact"), ("regular", "Regular"), ("roomy", "Roomy")])
                choice("Icon", $look.icon, [("badge", "Badge"), ("plain", "Plain"), ("none", "Hidden")])
                choice("Progress bars", $look.bar, [("thin", "Thin"), ("regular", "Regular"), ("thick", "Thick")])
            }
            Section {
                choice("Left side", $look.islandLeft, [("icon", "Icon"), ("value", "Value"), ("progress", "Progress ring"), ("none", "Nothing")])
                choice("Right side", $look.islandRight, [("value", "Value"), ("icon", "Icon"), ("progress", "Progress ring"), ("none", "Nothing")])
                choice("Colour", $look.islandColor, [("tint", "Card colour"), ("white", "White")])
            } header: { Text("Dynamic Island") } footer: {
                Text("iOS always draws the Dynamic Island black. Its font follows the choice above.")
            }
            Section {
                Button("Reset to \(fallback.lowercased())", role: .destructive) { look = LAStyle() }.disabled(look.isEmpty)
            }
        }
        .groupedForm()
        .navigationTitle(isDefaultLook ? "Default look" : "Style")
        .inlineTitle()
    }

    private func choice(_ title: String, _ value: Binding<String?>, _ options: [(String, String)]) -> some View {
        Picker(title, selection: value) {
            Text(fallback).tag(String?.none)
            ForEach(options, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
        }
    }

    /// Three states, so a choice can stay on the default.
    private func flag(_ title: String, _ value: Binding<Bool?>) -> some View {
        Picker(title, selection: value) {
            Text(fallback).tag(Bool?.none)
            Text("On").tag(Bool?.some(true))
            Text("Off").tag(Bool?.some(false))
        }
    }

    private func hexBinding(_ hex: Binding<String?>, fallback: String) -> Binding<Color> {
        Binding(
            get: { Color(hex: hex.wrappedValue ?? fallback) },
            set: { c in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
                let byte = { (v: CGFloat) in Int((min(max(v, 0), 1) * 255).rounded()) }
                hex.wrappedValue = String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
            })
    }
}

/// Settings → Live Activities → Default look. Applies to every activity without its own style.
struct LiveDefaultLookScreen: View {
    @State private var look = LAStyle.saved

    var body: some View {
        LiveStyleEditor(look: $look, sample: Self.sample, isDefaultLook: true)
            .onChange(of: look) { _, new in
                LAStyle.saved = new
            }
            .onDisappear { Task { await LiveActivities.redrawAll() } }
    }

    private static func sample(_ look: LAStyle) -> LACardModel {
        var s = InstinctActivityAttributes.ContentState(title: "Dinner from Tasty Thai", subtitle: "Driver is 6 minutes away", target: nil, status: "On the way", note: nil, updatedAt: .now)
        s.style = "progress"; s.progress = 0.6; s.symbol = "bag.fill"; s.color = "orange"; s.layout = "standard"
        s.look = look
        return LACardModel(kind: .custom, itemId: "preview", createdAt: .now, state: s)
    }
}
#endif
