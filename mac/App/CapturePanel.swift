import AppKit
import Carbon.HIToolbox
import SwiftUI

/// ⌃⌥Space from any app: a small floating box to add a to-do (with the same "tomorrow 5pm" and
/// "!" smarts as the app) or send Instinct a note, without switching windows.
@MainActor
final class CapturePanel {
    static let shared = CapturePanel()
    weak var store: AppStore?
    var theme = ThemeStore()
    private var panel: NSPanel?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var hotKeyRegistered = false

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "quickCaptureHotKey") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "quickCaptureHotKey") }
    }

    /// A Carbon hot key: works system-wide and needs no Accessibility permission.
    func registerHotKey() {
        guard hotKey == nil else { return }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { CapturePanel.shared.toggle() } }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x494E_5354), id: 1) // "INST"
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
        hotKeyRegistered = status == noErr
    }

    func unregisterHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        hotKeyRegistered = false
    }

    func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    func show() {
        guard let store, store.isPaired else { MacWindow.show(); return }
        let panel = self.panel ?? makePanel(store)
        self.panel = panel
        let host = NSHostingView(rootView: QuickCaptureView(close: { [weak self] in self?.close() }).environment(store).environment(theme).tint(theme.accentColor).preferredColorScheme(theme.appearance.colorScheme).notebookType())
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setContentSize(size)
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + f.height * 0.68))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        // Give focus back to whatever you were doing.
        if !(NSApp.windows.contains { $0.isVisible && $0 !== panel && $0.canBecomeMain }) { NSApp.hide(nil) }
    }

    private func makePanel(_ store: AppStore) -> NSPanel {
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 110),
                         styleMask: [.borderless, .fullSizeContentView],
                         backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct QuickCaptureView: View {
    @Environment(AppStore.self) private var store
    let close: () -> Void
    @State private var text = ""
    @State private var asNote = false
    @State private var sent = false
    @FocusState private var focused: Bool

    var body: some View {
        let marked = asNote ? (title: text, priority: nil) : SmartCapture.priority(text)
        let parsed = SmartCapture.parse(marked.title)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: sent ? "checkmark.circle.fill" : asNote ? "note.text" : "light.beacon.max")
                    .font(.title2).foregroundStyle(sent ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                    .contentTransition(.symbolEffect(.replace))
                TextField(asNote ? "Tell your agent something…" : "Add a to-do… (“call mom tomorrow 5pm !”)", text: $text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit(submit)
            }
            HStack(spacing: 8) {
                Picker("", selection: $asNote) {
                    Text("To-do").tag(false)
                    Text("Note").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 140)
                if let p = parsed {
                    chip(Fmt.dueText(p.due), "clock", p.past ? .red : Theme.accent)
                }
                if let level = marked.priority { chip(level.label, "exclamationmark", level.color) }
                Spacer()
                Text(sent ? "Added" : "⏎ to add · esc to close").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        .onAppear { focused = true }
        .onExitCommand(perform: close)
    }

    private func chip(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }

    /// True while a save is in flight: a second Return waits instead of sending the same to-do again.
    @State private var sending = false

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return close() }
        guard !sending else { return }
        let note = asNote
        sending = true
        Task {
            defer { sending = false }
            if await store.capture(t, asNote: note, due: nil) {
                text = ""
                sent = true
                try? await Task.sleep(for: .milliseconds(650))
                sent = false
                close()
            }
        }
    }
}
