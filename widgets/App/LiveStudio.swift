#if os(iOS)
import SwiftUI

// MARK: - What you're building

private let layoutChoices: [(id: String, label: String, symbol: String, blurb: String)] = [
    ("standard", "Standard", "rectangle.fill", "Icon, title and one value"),
    ("hero", "Hero", "textformat.size", "One big number"),
    ("journey", "Journey", "arrow.left.and.right", "From → to, with a dot"),
    ("steps", "Steps", "rectangle.split.3x1.fill", "A job in stages"),
    ("ring", "Ring", "circle.dotted", "A gauge that fills"),
    ("stats", "Stats", "chart.bar.xaxis", "A few numbers"),
]

private let colorChoices = ["red", "orange", "yellow", "green", "mint", "teal", "cyan", "blue", "indigo", "purple", "pink", "brown", "gray"]

private let symbolChoices = [
    "sparkles", "timer", "hourglass", "stopwatch.fill", "alarm.fill", "brain.head.profile", "book.fill", "pencil", "graduationcap.fill",
    "figure.run", "figure.walk", "dumbbell.fill", "heart.fill", "fork.knife", "cup.and.saucer.fill", "cart.fill", "shippingbox.fill",
    "car.fill", "bus.fill", "airplane", "tram.fill", "house.fill", "phone.fill", "person.2.fill", "calendar", "bell.fill", "music.note",
    "moon.fill", "flame.fill", "drop.fill", "bolt.fill", "star.fill", "gift.fill", "creditcard.fill", "washer.fill", "checkmark.seal.fill",
]

private let styleLabels: [String: String] = ["countdown": "Counts down", "timer": "Counts up", "progress": "Percent", "status": "Words"]

struct LiveDraft {
    var title = ""
    var subtitle = ""
    var layout = "standard"
    var style = "status"
    var symbol = "light.beacon.max"
    /// nil = the app's accent colour.
    var color: String?
    var minutes = 25
    var progress = 0.4
    var status = ""
    var valueText = ""
    var note = ""
    var fromLabel = ""
    var toLabel = ""
    var steps = 4
    var step = 1
    var metricLabels = ["", "", ""]
    var metricValues = ["", "", ""]
    var dismissMinutes = 0
    var presetName: String?
    var look = LAStyle()

    init(preset: LivePresetItem? = nil) {
        guard let preset else { return }
        let f = preset.fields
        presetName = preset.name
        layout = f.layout ?? "standard"
        style = f.style ?? "status"
        symbol = f.symbol ?? "light.beacon.max"
        color = f.color
        subtitle = f.subtitle ?? ""
        status = f.status ?? ""
        note = f.note ?? ""
        fromLabel = f.fromLabel ?? ""
        toLabel = f.toLabel ?? ""
        steps = f.steps ?? 4
        step = min(f.step ?? 1, steps)
        progress = f.progress ?? 0.4
        minutes = f.durationMinutes ?? 25
        dismissMinutes = f.dismissInMinutes ?? 0
        look = f.look ?? LAStyle()
        for (i, m) in (f.metrics ?? []).prefix(3).enumerated() { metricLabels[i] = m.label; metricValues[i] = m.value }
        if !Self.styles(for: layout).contains(style) { style = Self.styles(for: layout)[0] }
    }

    /// A running one, ready to change. A countdown keeps its end time unless you change the minutes.
    init(activity a: AgentLiveActivity) {
        title = a.title
        subtitle = a.subtitle ?? ""
        layout = a.layout ?? "standard"
        style = a.style
        symbol = a.symbol ?? "light.beacon.max"
        color = a.color
        status = a.status ?? ""
        valueText = a.valueText ?? ""
        note = a.note ?? ""
        fromLabel = a.fromLabel ?? ""
        toLabel = a.toLabel ?? ""
        steps = a.steps ?? 4
        step = min(a.step ?? 1, steps)
        progress = a.progress ?? 0.4
        if let t = a.targetAt { minutes = max(1, Int((t.timeIntervalSinceNow / 60).rounded())) }
        dismissMinutes = a.dismissInMinutes ?? 0
        look = a.look ?? LAStyle()
        for (i, m) in (a.metrics ?? []).prefix(3).enumerated() { metricLabels[i] = m.label; metricValues[i] = m.value }
        originalMinutes = minutes
    }

    /// For an edit: the minutes it had when you opened it (a countdown is only restarted if they change).
    var originalMinutes: Int?

    /// What to send to change a running one. Text you cleared is cleared there too.
    func editPayload() -> [String: Any] {
        var b: [String: Any] = ["title": title.trimmingCharacters(in: .whitespacesAndNewlines), "layout": layout, "style": style,
                                "symbol": symbol, "color": color ?? NSNull(), "look": look.isEmpty ? NSNull() : look.bridgeFields,
                                "dismiss_in_minutes": dismissMinutes]
        for (key, value) in [("subtitle", subtitle), ("status", status), ("note", note), ("value_text", valueText)] {
            b[key] = nonEmpty(value) ?? NSNull()
        }
        if layout == "journey" { b["from_label"] = nonEmpty(fromLabel) ?? NSNull(); b["to_label"] = nonEmpty(toLabel) ?? NSNull() }
        if layout == "steps" { b["steps"] = steps; b["step"] = step }
        if layout == "stats" { b["metrics"] = metrics.map { ["label": $0.label, "value": $0.value] } }
        if usesProgress { b["progress"] = (progress * 100).rounded() / 100 }
        if style == "countdown" && minutes != originalMinutes { b["duration_minutes"] = minutes }
        return b
    }

    /// What can drive each layout's big value.
    static func styles(for layout: String) -> [String] {
        switch layout {
        case "hero": ["countdown", "timer", "status"]
        case "journey": ["countdown", "progress"]
        case "steps": ["status"]
        case "ring": ["progress"]
        case "stats": ["timer", "countdown", "progress", "status"]
        default: ["countdown", "timer", "progress", "status"]
        }
    }

    mutating func setLayout(_ l: String) {
        layout = l
        if !Self.styles(for: l).contains(style) { style = Self.styles(for: l)[0] }
    }

    var metrics: [LiveMetric] {
        (0..<3).compactMap { i in
            let l = metricLabels[i].trimmingCharacters(in: .whitespaces), v = metricValues[i].trimmingCharacters(in: .whitespaces)
            return l.isEmpty || v.isEmpty ? nil : LiveMetric(label: l, value: v)
        }
    }

    var usesProgress: Bool { style == "progress" || layout == "ring" }

    /// Why it can't start yet, in plain words.
    var problem: String? {
        if title.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a title." }
        if layout == "stats" && metrics.isEmpty { return "Add at least one number (a label and a value)." }
        if layout == "steps" && status.trimmingCharacters(in: .whitespaces).isEmpty { return "Name the current step." }
        if style == "status" && layout != "steps" && layout != "stats" && status.trimmingCharacters(in: .whitespaces).isEmpty && valueText.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Say what it should show (the status)."
        }
        return nil
    }

    private func nonEmpty(_ s: String) -> String? { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What the preview draws (a countdown here always has `minutes` left from `now`).
    func model(now: Date) -> LACardModel {
        let s = InstinctActivityAttributes.ContentState(
            title: nonEmpty(title) ?? "Your title", subtitle: nonEmpty(subtitle),
            target: style == "countdown" ? now.addingTimeInterval(Double(minutes) * 60) : nil,
            status: nonEmpty(status), note: nonEmpty(note), updatedAt: now,
            style: style, progress: usesProgress ? progress : nil, symbol: symbol, color: color,
            startedAt: style == "timer" ? now : nil,
            layout: layout, valueText: nonEmpty(valueText), fromLabel: nonEmpty(fromLabel), toLabel: nonEmpty(toLabel),
            step: layout == "steps" ? step : nil, steps: layout == "steps" ? steps : nil,
            metrics: layout == "stats" ? metrics : nil,
            look: look.isEmpty ? nil : look
        )
        return LACardModel(kind: .custom, itemId: "preview", createdAt: now, state: s)
    }

    /// The look only (what a saved preset keeps), as the bridge's fields.
    func lookFields() -> [String: Any] {
        var b: [String: Any] = ["layout": layout, "style": style, "symbol": symbol, "dismiss_in_minutes": dismissMinutes]
        if let color { b["color"] = color }
        if !look.isEmpty { b["look"] = look.bridgeFields }
        if let v = nonEmpty(subtitle) { b["subtitle"] = v }
        if let v = nonEmpty(status) { b["status"] = v }
        if let v = nonEmpty(note) { b["note"] = v }
        if let v = nonEmpty(fromLabel), layout == "journey" { b["from_label"] = v }
        if let v = nonEmpty(toLabel), layout == "journey" { b["to_label"] = v }
        if layout == "steps" { b["steps"] = steps; b["step"] = step }
        if layout == "stats" { b["metrics"] = metrics.map { ["label": $0.label, "value": $0.value] } }
        if usesProgress { b["progress"] = (progress * 100).rounded() / 100 }
        if style == "countdown" { b["duration_minutes"] = minutes }
        return b
    }

    /// What to send to start it.
    func startPayload() -> [String: Any] {
        var b = lookFields()
        b["title"] = title.trimmingCharacters(in: .whitespacesAndNewlines)
        b["key"] = "app-\(UUID().uuidString.prefix(8).lowercased())"
        if let v = nonEmpty(valueText) { b["value_text"] = v }
        if let p = presetName { b["preset"] = p }
        return b
    }
}

// MARK: - A live card on Today

/// Your agent's (or your own) Live Activity, drawn the way it looks on the Lock Screen.
struct LiveCardRow: View {
    @Environment(AppStore.self) private var store
    let activity: AgentLiveActivity

    var body: some View {
        let a = activity
        LACardSurface(model: LACardModel(kind: .custom, itemId: a.id, createdAt: a.createdAt ?? a.updatedAt, state: LiveActivities.agentState(a)))
            .overlay(alignment: .topTrailing) {
                Button { Task { await store.dismissAgentActivity(a) } } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 24).background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain).padding(10).accessibilityLabel("Remove")
            }
            .contentShape(Rectangle())
            .onTapGesture { if let link = a.link { Platform.open(link) } }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Remove") { Task { await store.dismissAgentActivity(a) } }
    }
}

// MARK: - The studio: presets, yours, and what's running

struct LiveStudioScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @State private var presets: [LivePresetItem] = []
    @State private var loaded = false
    @State private var loadError: String?
    @State private var building: BuildRequest?

    private struct BuildRequest: Identifiable {
        let id = UUID()
        let preset: LivePresetItem?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !store.agentActivities.isEmpty { runningSection }
                section("Start from a preset", presets.filter { !$0.isSaved })
                if presets.contains(where: \.isSaved) { section("Saved looks", presets.filter(\.isSaved)) }
                Button { building = BuildRequest(preset: nil) } label: {
                    Label("Build one from scratch", systemImage: "plus")
                        .font(.system(.body, design: Theme.design).weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .foregroundStyle(.primary)
                        .paperCard()
                }
                .buttonStyle(.plain)
                if let e = loadError { ErrorBanner(text: e) }
                Text("Your agent can start these too, from the same presets, or save looks of its own. They show up here.")
                    .font(.system(.footnote, design: Theme.design).italic()).foregroundStyle(Color.pencil)
            }
            .padding(.horizontal).padding(.bottom, 32).padding(.top, 8)
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .background(ThemedBackground())
        .navigationTitle("Live Activities")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $building) { req in
            LiveBuilderScreen(draft: LiveDraft(preset: req.preset), onSaved: { Task { await load() } })
        }
    }

    private func load() async {
        do {
            presets = try await store.loadLivePresets()
            loadError = nil
        } catch {
            loadError = presets.isEmpty ? "Couldn't load presets. Check your connection and try again." : nil
        }
        loaded = true
    }

    private var runningSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Running now", symbol: "bolt.fill")
            ForEach(store.agentActivities) { a in
                HStack(spacing: 12) {
                    Image(systemName: Platform.symbolName(a.symbol)).foregroundStyle(agentColor(a.color) ?? theme.accentColor).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.title).font(.system(.subheadline, design: Theme.design).weight(.semibold)).lineLimit(1)
                        Text(a.source == "user" ? "Made by you" : "From your agent").font(.caption).foregroundStyle(Color.pencil)
                    }
                    Spacer()
                    Button("Edit") { store.editingLive = a }
                        .font(.system(.subheadline, design: Theme.design)).buttonStyle(.borderless)
                    Button("End") { Task { await store.endLiveActivity(a) } }
                        .font(.system(.subheadline, design: Theme.design)).foregroundStyle(.red).buttonStyle(.borderless)
                }
                .padding(12).paperCard()
            }
        }
    }

    private func section(_ title: String, _ items: [LivePresetItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, symbol: "square.grid.2x2")
            if items.isEmpty && !loaded { ProgressView().frame(maxWidth: .infinity).padding() }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(items) { p in
                    Button { building = BuildRequest(preset: p) } label: { PresetTile(preset: p) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if p.isSaved {
                                Button(role: .destructive) {
                                    presets.removeAll { $0.name == p.name }
                                    Task { await store.deleteLivePreset(p) }
                                } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                }
            }
        }
    }
}

private struct PresetTile: View {
    @Environment(ThemeStore.self) private var theme
    let preset: LivePresetItem

    var body: some View {
        let tint = agentColor(preset.fields.color) ?? theme.accentColor
        let light = preset.fields.color == "yellow" || (agentColorLuminance(preset.fields.color) ?? 0) > 0.5
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: Platform.symbolName(preset.fields.symbol))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(light ? Color.black.opacity(0.8) : .white)
                    .frame(width: 32, height: 32)
                    .background(tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Spacer()
                Text((preset.fields.layout ?? "standard").uppercased())
                    .font(.system(size: 9, weight: .semibold, design: Theme.design)).tracking(0.8).foregroundStyle(Color.pencil)
            }
            Text(preset.label).font(.system(.subheadline, design: Theme.design).weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(preset.description).font(.system(.caption, design: Theme.design)).foregroundStyle(Color.pencil).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if preset.isSaved {
                Text(preset.source == "user" ? "Yours" : "Saved by your agent").font(.system(size: 10, design: Theme.design).italic()).foregroundStyle(tint)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
        .paperCard()
    }
}

// MARK: - The builder

struct LiveBuilderScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @State var draft: LiveDraft
    /// Set when changing one that's running (yours or Instinct's) rather than starting a new one.
    var editing: AgentLiveActivity? = nil
    var onSaved: () -> Void = {}
    @State private var previewStart = Date.now
    @State private var error: String?
    @State private var busy = false
    @State private var naming = false
    @State private var presetName = ""

    var body: some View {
        NavigationStack {
            FyrForm {
                Section {
                    LACardPreview(model: draft.model(now: previewStart))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } header: { Text("Preview") }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                Section("What it says") {
                    TextField("Title", text: $draft.title)
                    TextField("Second line (optional)", text: $draft.subtitle)
                }

                Section("Layout") { layoutPicker }

                Section("Look") {
                    colorPicker
                    symbolGrid
                    NavigationLink {
                        LiveStyleEditor(look: $draft.look) { l in
                            var d = draft
                            d.look = l
                            return d.model(now: previewStart)
                        }
                    } label: {
                        LabeledContent("Style", value: draft.look.isEmpty ? "My default" : "Custom")
                    }
                }

                driverSection
                layoutSection

                Section("More") {
                    TextField("Note at the bottom (optional)", text: $draft.note)
                    if draft.layout != "steps" && draft.layout != "stats" || draft.style == "status" {
                        TextField("Big value, in your words (optional)", text: $draft.valueText)
                    }
                    Picker("Keep it after it ends", selection: $draft.dismissMinutes) {
                        Text("Remove right away").tag(0)
                        Text("5 minutes").tag(5)
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                    }
                }

                if let p = draft.problem ?? error {
                    Section { Label(p, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(draft.problem == nil ? .red : Color.pencil) }
                }
                Section {
                    Button { naming = true } label: { Label("Save this look as a preset", systemImage: "square.and.arrow.down") }
                        .disabled(draft.problem != nil && draft.title.isEmpty)
                } footer: { Text("A preset keeps the layout, icon and colour so you (and your agent) can start it again in a tap.") }
            }
            .groupedForm()
            .navigationTitle(editing == nil ? "New Live Activity" : "Edit Live Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing != nil ? (busy ? "Saving…" : "Save") : (busy ? "Starting…" : "Start")) { Task { await start() } }
                        .fontWeight(.semibold)
                        .disabled(draft.problem != nil || busy)
                }
            }
            .alert("Name this preset", isPresented: $naming) {
                TextField("e.g. Study block", text: $presetName)
                Button("Save") { Task { await savePreset() } }
                Button("Cancel", role: .cancel) {}
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .notebookType()
    }

    // MARK: Sections

    private var layoutPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(layoutChoices, id: \.id) { l in
                    let on = draft.layout == l.id
                    Button { withAnimation(.snappy) { draft.setLayout(l.id) } } label: {
                        VStack(spacing: 5) {
                            Image(systemName: Platform.symbolName(l.symbol)).font(.system(size: 17))
                            Text(l.label).font(.system(size: 12, weight: .semibold, design: Theme.design))
                        }
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .frame(width: 74, height: 56)
                        .background(on ? theme.accentColor : Color.fieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .overlay(alignment: .bottomLeading) { EmptyView() }
    }

    private var colorPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                swatch(nil, theme.accentColor)
                ForEach(colorChoices, id: \.self) { name in swatch(name, agentColor(name) ?? .gray) }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
    }

    private func swatch(_ name: String?, _ color: Color) -> some View {
        Button { draft.color = name } label: {
            Circle().fill(color).frame(width: 30, height: 30)
                .overlay { if draft.color == name { Circle().strokeBorder(Color.primary, lineWidth: 2).padding(-4) } }
                .padding(4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name?.capitalized ?? "Theme colour")
    }

    private var symbolGrid: some View {
        let symbols = symbolChoices.filter { UIImage(systemName: $0) != nil }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            ForEach(symbols, id: \.self) { s in
                let on = draft.symbol == s
                Button { draft.symbol = s } label: {
                    Image(systemName: s).font(.system(size: 17))
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(on ? theme.accentColor : Color.fieldBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var driverSection: some View {
        let styles = LiveDraft.styles(for: draft.layout)
        Section("What drives it") {
            if styles.count > 1 {
                Picker("Shows", selection: $draft.style) {
                    ForEach(styles, id: \.self) { Text(styleLabels[$0] ?? $0).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            switch draft.style {
            case "countdown":
                Stepper(value: $draft.minutes, in: 1...480, step: draft.minutes >= 60 ? 15 : 5) {
                    Text("Counts down \(Self.minutesText(draft.minutes))")
                }
            case "timer":
                Text("Counts up from the moment you start it.").font(.footnote).foregroundStyle(Color.pencil)
            case "progress":
                VStack(alignment: .leading) {
                    Text("Starts at \(Int((draft.progress * 100).rounded()))%").font(.subheadline)
                    Slider(value: $draft.progress, in: 0...1, step: 0.05).tint(theme.accentColor)
                }
                Text("Your agent (or you) can move it along later.").font(.footnote).foregroundStyle(Color.pencil)
            default:
                if draft.layout != "steps" { TextField("Status (e.g. Gate B7)", text: $draft.status) }
            }
        }
    }

    @ViewBuilder private var layoutSection: some View {
        switch draft.layout {
        case "journey":
            Section("Journey") {
                TextField("From (e.g. AUS)", text: $draft.fromLabel)
                TextField("To (e.g. ORD)", text: $draft.toLabel)
                if draft.style != "status" { TextField("Status (optional)", text: $draft.status) }
            }
        case "steps":
            Section("Steps") {
                Stepper("\(draft.steps) steps", value: $draft.steps, in: 2...8)
                    .onChange(of: draft.steps) { _, n in draft.step = min(draft.step, n) }
                Stepper("On step \(draft.step)", value: $draft.step, in: 1...draft.steps)
                TextField("Name the current step", text: $draft.status)
            }
        case "stats":
            Section("Numbers (up to three)") {
                ForEach(0..<3, id: \.self) { i in
                    HStack {
                        TextField("Label", text: $draft.metricLabels[i]).frame(maxWidth: 120)
                        Divider()
                        TextField("Value", text: $draft.metricValues[i])
                    }
                }
                if draft.style == "status" { TextField("Status (optional)", text: $draft.status) }
            }
        default:
            EmptyView()
        }
    }

    private static func minutesText(_ m: Int) -> String {
        if m < 60 { return "\(m) min" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) hr" : "\(h) hr \(r) min"
    }

    // MARK: Actions

    private func start() async {
        busy = true
        error = nil
        let failure = if let a = editing { await store.editLiveActivity(a, draft.editPayload()) } else { await store.startLiveActivity(draft.startPayload()) }
        if let e = failure {
            error = e
            busy = false
            return
        }
        busy = false
        dismiss()
    }

    private func savePreset() async {
        let label = presetName.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return }
        var slug = label.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        while slug.contains("--") { slug = slug.replacingOccurrences(of: "--", with: "-") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if !(slug.first?.isLetter ?? false) { slug = "my-\(slug)" }
        var body = draft.lookFields()
        body["name"] = String(slug.prefix(32))
        body["label"] = label
        body["description"] = draft.subtitle.isEmpty ? "Saved from the builder" : draft.subtitle
        if let e = await store.saveLivePreset(body) { error = e; return }
        store.show("Saved “\(label)”")
        presetName = ""
        onSaved()
    }
}
#endif
