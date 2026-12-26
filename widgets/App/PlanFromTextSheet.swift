import ImageIO
import PhotosUI
import SwiftUI
import Vision
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Paste a syllabus or snap a whiteboard: Instinct finds the to-dos, you check them, then add them in one go.
struct PlanFromTextSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var photo: PhotosPickerItem?
    @State private var tasks: [PlannedTask] = []
    @State private var usedModel = false
    @State private var working = false
    @State private var reading = false
    @State private var adding = false
    @State private var picking: PlannedTask.ID?
    @FocusState private var editing: Bool

    init(initialText: String = "") { _text = State(initialValue: initialText) }

    private var included: [PlannedTask] { tasks.filter(\.include) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    input
                    if !tasks.isEmpty { results }
                }
                .padding()
            }
            .background(Color.groupedBackground.ignoresSafeArea())
            .navigationTitle("Plan from text")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if !tasks.isEmpty {
                        Button(adding ? "Adding…" : "Add \(included.count)") { Task { await add() } }
                            .disabled(included.isEmpty || adding)
                    }
                }
            }
            .onChange(of: photo) { _, item in if let item { Task { await read(item) } } }
            .sheet(item: Binding(get: { picking.map(PickID.init) }, set: { picking = $0?.id })) { p in
                DuePicker(due: binding(p.id).due)
            }
        }
        .notebookType()
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Paste a syllabus, an email, a to-do dump…")
                        .font(.system(.body, design: Theme.design)).foregroundStyle(Color.pencil)
                        .padding(.horizontal, 5).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .focused($editing)
                    .font(.system(.body, design: Theme.design))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: tasks.isEmpty ? 200 : 90)
            }
            .padding(10)
            .background(Color.fieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                // The system paste button never shows the "Allow Paste" prompt.
                PasteButton(payloadType: String.self) { strings in
                    let s = strings.joined(separator: "\n")
                    if !s.isEmpty { text = text.isEmpty ? s : text + "\n" + s }
                }
                .labelStyle(.titleAndIcon)
                PhotosPicker(selection: $photo, matching: .images) {
                    Label(reading ? "Reading…" : "From a photo", systemImage: "text.viewfinder")
                }
                .disabled(reading)
                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button { Task { await find() } } label: {
                HStack {
                    if working { ProgressView().controlSize(.small) }
                    Text(working ? "Reading it…" : tasks.isEmpty ? "Find to-dos" : "Look again")
                }
                .font(.system(.headline, design: Theme.design))
                .frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Label(OnDeviceAI.isAvailable ? "Private: read by Apple Intelligence on this device" : "Private: read line by line on this device",
                  systemImage: "lock.shield")
                .font(.system(.caption, design: Theme.design)).foregroundStyle(Color.pencil)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(tasks.count) found").font(.system(.title3, design: Theme.design).weight(.semibold))
                Spacer()
                Text(usedModel ? "Apple Intelligence" : "Basic mode")
                    .font(.system(.caption, design: Theme.design).weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.fieldBackground, in: Capsule())
            }
            ForEach($tasks) { $t in
                HStack(alignment: .top, spacing: 10) {
                    Button { t.include.toggle() } label: {
                        Image(systemName: t.include ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(t.include ? theme.accentColor : Color.pencil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t.include ? "Included" : "Left out")
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("To-do", text: $t.title, axis: .vertical)
                            .font(.system(.body, design: Theme.design))
                        HStack(spacing: 8) {
                            Menu {
                                Button("No deadline") { t.due = nil }
                                Button("Tonight, 8 PM") { t.due = Self.at(hour: 20, daysFromNow: 0) }
                                Button("Tomorrow, 8 AM") { t.due = Self.at(hour: 8, daysFromNow: 1) }
                                Button("Pick a time…") { picking = t.id }
                            } label: {
                                Label(t.due.map { Fmt.dueText($0) } ?? "No deadline", systemImage: "calendar")
                                    .font(.system(.caption, design: Theme.design))
                            }
                            Picker("Priority", selection: $t.priority) {
                                ForEach(PriorityLevel.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .paperCard()
                .opacity(t.include ? 1 : 0.5)
            }
        }
    }

    // MARK: Actions

    private func find() async {
        editing = false
        working = true
        let r = await OnDeviceAI.plan(from: text)
        withAnimation(.snappy) {
            tasks = r.tasks
            usedModel = r.usedModel
        }
        working = false
        if r.tasks.isEmpty { store.show("Didn't find any to-dos in that.") }
    }

    private func add() async {
        adding = true
        var count = 0
        for t in included {
            var d = TodoDraft()
            d.title = t.title
            d.priority = t.priority
            if let due = t.due { d.hasDeadline = true; d.due = due }
            if t.source != t.title { d.notes = "From: \(t.source.prefix(80))" }
            if await store.save(d) { count += 1 }
        }
        adding = false
        Platform.success()
        store.show("Added \(count) to-do\(count == 1 ? "" : "s")")
        dismiss()
    }

    /// Reads the text in a photo with Vision, on the device.
    private func read(_ item: PhotosPickerItem) async {
        reading = true
        defer { reading = false; photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            store.show("Couldn't open that photo.")
            return
        }
        let lines: [String] = await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }.value
        guard !lines.isEmpty else { store.show("No text found in that photo."); return }
        let found = lines.joined(separator: "\n")
        text = text.isEmpty ? found : text + "\n" + found
        await find()
    }

    private func binding(_ id: PlannedTask.ID) -> Binding<PlannedTask> {
        Binding(get: { tasks.first { $0.id == id } ?? PlannedTask(title: "", priority: .normal, source: "") },
                set: { new in if let i = tasks.firstIndex(where: { $0.id == id }) { tasks[i] = new } })
    }

    private static func at(hour: Int, daysFromNow: Int) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: daysFromNow, to: .now)!
        return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }
}

private struct PickID: Identifiable { let id: UUID }

private struct DuePicker: View {
    @Binding var due: Date?
    @Environment(\.dismiss) private var dismiss
    @State private var value = Date.now

    var body: some View {
        NavigationStack {
            DatePicker("Due", selection: $value, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .padding()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Set") { due = value; dismiss() } }
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
        }
        .onAppear { value = due ?? .now }
        .presentationDetents([.medium])
    }
}
