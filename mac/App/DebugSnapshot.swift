#if DEBUG
import AppKit

/// Development only: launch with `-snapshotDir /some/folder` and the app saves its main window to
/// window.png every 2 seconds, and switches section when you write a name (today, deadlines, week,
/// map, settings) into /some/folder/tab. Lets the app be checked without screen-recording rights.
@MainActor
enum DebugSnapshot {
    static func start(_ store: AppStore) {
        guard let dir = UserDefaults.standard.string(forKey: "snapshotDir") else { return }
        let folder = URL(fileURLWithPath: dir)
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(2))
                let tabFile = folder.appending(path: "tab")
                if let t = try? String(contentsOf: tabFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) {
                    try? FileManager.default.removeItem(at: tabFile)
                    switch t {
                    case "today": store.tab = .today
                    case "deadlines": store.tab = .deadlines
                    case "week": store.tab = .week
                    case "map": store.tab = .map
                    case "workspace": store.tab = .workspace
                    case "settings": store.tab = .settings
                    case "makerspace": store.tab = .makerspace
                    case "activity": store.tab = .activity
                    case "agents": store.tab = .agents
                    case "new": store.editing = TodoDraft()
                    case "cancel": store.editing = nil
                    case "capture": CapturePanel.shared.show()
                    case "close": CapturePanel.shared.close()
                    default: break
                    }
                }
                // The floating capture box, when it's open.
                if let p = NSApp.windows.first(where: { $0.isVisible && $0 is NSPanel && $0.frame.height < 200 && $0.frame.width > 300 }),
                   let v = p.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: r)
                    try? r.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "panel.png"))
                }
                guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 }),
                      let view = w.contentView?.superview ?? w.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "window.png"))
                if let sheet = w.attachedSheet, let sv = sheet.contentView?.superview ?? sheet.contentView,
                   let sr = sv.bitmapImageRepForCachingDisplay(in: sv.bounds) {
                    sv.cacheDisplay(in: sv.bounds, to: sr)
                    try? sr.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "sheet.png"))
                }
                // What's on screen, as text (for parts a bitmap can't capture, like the glass sidebar).
                var lines: [String] = []
                func walk(_ v: NSView, _ depth: Int) {
                    if let t = v as? NSTableView {
                        lines.append("table rows=\(t.numberOfRows) visible=\(!t.isHiddenOrHasHiddenAncestor) frame=\(t.frame)")
                        if let r = t.bitmapImageRepForCachingDisplay(in: t.bounds) {
                            t.cacheDisplay(in: t.bounds, to: r)
                            try? r.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "sidebar.png"))
                        }
                    }
                    v.subviews.forEach { walk($0, depth + 1) }
                }
                walk(view, 0)
                let ax = (w.accessibilityChildren() ?? []).count
                lines.append("ax children=\(ax)")
                lines.append("hotkey registered=\(CapturePanel.shared.hotKeyRegistered)")
                try? lines.joined(separator: "\n").write(to: folder.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
            }
        }
    }
}
#endif
