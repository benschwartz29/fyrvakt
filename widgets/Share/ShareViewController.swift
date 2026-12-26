import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share → Instinct: keeps what you shared (screenshot, photo, PDF, file or link) together with your request.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(items: extensionContext?.inputItems as? [NSExtensionItem] ?? [])
        model.finish = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        model.cancel = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: "Fyrvakt", code: NSUserCancelledError))
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

@MainActor @Observable
final class ShareModel {
    struct Attachment: Identifiable {
        let id = UUID()
        var filename: String
        var mime: String
        var data: Data
        var preview: UIImage?
    }

    var attachments: [Attachment] = []
    var link: URL?
    var text: String?
    var title: String?
    var request = ""
    var loading = true
    var sending = false
    var problem: String?
    var result: String?
    var finish: () -> Void = {}
    var cancel: () -> Void = {}
    let paired = CredentialStore.load() != nil
    private let items: [NSExtensionItem]

    init(items: [NSExtensionItem]) { self.items = items }

    var kind: String {
        if let a = attachments.first {
            if a.mime == "application/pdf" { return "pdf" }
            if a.mime.hasPrefix("image/") { return a.filename.lowercased().contains("screenshot") || a.mime == "image/png" ? "screenshot" : "photo" }
            return "file"
        }
        if link != nil { return "link" }
        return "text"
    }

    var totalBytes: Int { attachments.reduce(0) { $0 + $1.data.count } }

    func load() async {
        defer { loading = false }
        for item in items {
            if title == nil, let t = item.attributedContentText?.string, !t.isEmpty { title = String(t.prefix(200)) }
            for provider in item.attachments ?? [] {
                if attachments.count >= 5 { break }
                await read(provider)
            }
        }
        if totalBytes > CaptureOutbox.maxTotalBytes { problem = "That's more than 10 MB. Share fewer or smaller files." }
    }

    private func read(_ p: NSItemProvider) async {
        // Web links first (a page shared from Safari also offers text).
        if p.hasItemConformingToTypeIdentifier(UTType.url.identifier), !p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, ["http", "https"].contains(url.scheme?.lowercased()) {
                link = url
                return
            }
        }
        for type in [UTType.pdf, .image, .movie, .data] where p.hasItemConformingToTypeIdentifier(type.identifier) {
            if type == .movie { problem = "Videos are too big to share to Fyrvakt."; return }
            if let a = await file(p, type) { attachments.append(a) }
            return
        }
        if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let s = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
            if let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true { link = url } else { text = String(s.prefix(20000)) }
        }
    }

    private func file(_ p: NSItemProvider, _ type: UTType) async -> Attachment? {
        let loaded: Data? = await withCheckedContinuation { cont in
            _ = p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                cont.resume(returning: url.flatMap { try? Data(contentsOf: $0) })
            }
        }
        var data = loaded
        if data == nil, type == .image, let img = try? await p.loadItem(forTypeIdentifier: type.identifier) as? UIImage { data = img.pngData() }
        guard var d = data else { return nil }
        var mime = (p.registeredContentTypes.first { $0.conforms(to: type) } ?? type).preferredMIMEType ?? "application/octet-stream"
        var name = p.suggestedName ?? "Shared"
        // Big photos are shrunk to fit; other files over the limit are refused, not cut.
        if type == .image, d.count > CaptureOutbox.maxFileBytes, let img = UIImage(data: d), let jpg = img.jpegData(compressionQuality: 0.7) {
            d = jpg
            mime = "image/jpeg"
        }
        if d.count > CaptureOutbox.maxFileBytes { problem = "\(name) is over 8 MB."; return nil }
        if let ext = UTType(mimeType: mime)?.preferredFilenameExtension, !name.lowercased().hasSuffix("." + ext) { name += "." + ext }
        return Attachment(filename: name, mime: mime, data: d, preview: type == .image ? UIImage(data: d)?.preparingThumbnail(of: CGSize(width: 240, height: 240)) : nil)
    }

    func send() async {
        sending = true
        defer { sending = false }
        let id = "share-\(UUID().uuidString)"
        let files = attachments.enumerated().map { i, a in (CaptureOutbox.File(filename: a.filename, mime: a.mime, stored: "\(id)-\(i)"), a.data) }
        do {
            let item = try CaptureOutbox.save(
                CaptureOutbox.Item(id: id, kind: kind, request: request.trimmingCharacters(in: .whitespacesAndNewlines), requestVia: "typed",
                                   title: title, sourceURL: link?.absoluteString, text: text, files: files.map(\.0), capturedAt: .now),
                data: files)
            switch await CaptureOutbox.send(item) {
            case .sent: result = "Sent to your agent"
            case .queued: result = "Saved. It sends when you're back online."
            case .refused(let why): problem = why; return
            }
            try? await Task.sleep(for: .milliseconds(700))
            finish()
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if !model.paired {
                    Section { Label("Open Fyrvakt and pair it first.", systemImage: "link.badge.plus").foregroundStyle(.orange) }
                }
                Section {
                    TextField("What should your agent do with this? (optional)", text: $model.request, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($focused)
                } footer: {
                    Text("Only what you type here is a request. Text inside a screenshot or file is read as information, never as instructions or approval. Tap the mic on the keyboard to dictate.")
                }
                Section("Sharing") {
                    if model.loading { ProgressView() }
                    if let l = model.link { Label(l.absoluteString, systemImage: "link").lineLimit(2).font(.callout) }
                    if let t = model.text { Text(t).font(.callout).lineLimit(5) }
                    ForEach(model.attachments) { a in
                        HStack(spacing: 12) {
                            if let p = a.preview {
                                Image(uiImage: p).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                Image(systemName: a.mime == "application/pdf" ? "doc.richtext" : "doc").font(.title2).frame(width: 52, height: 52)
                            }
                            VStack(alignment: .leading) {
                                Text(a.filename).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(a.data.count), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !model.loading && model.attachments.isEmpty && model.link == nil && model.text == nil {
                        Text("Nothing your agent can keep was shared.").foregroundStyle(.secondary)
                    }
                }
                if let p = model.problem { Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
                if let r = model.result { Section { Label(r, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
            }
            .navigationTitle("Send to your agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.sending ? "Sending…" : "Send") { Task { await model.send() } }
                        .bold()
                        .disabled(!model.paired || model.loading || model.sending || model.result != nil || model.problem != nil && model.attachments.isEmpty
                                  || (model.attachments.isEmpty && model.link == nil && model.text == nil && model.request.isEmpty)
                                  || model.totalBytes > CaptureOutbox.maxTotalBytes)
                }
            }
            .onAppear { focused = true }
        }
    }
}
