import SwiftUI

// MARK: - Waiting on you (Today)

/// Questions, approvals and drafts from your agent, answered with a tap.
struct WaitingOnYouSection: View {
    @Environment(AppStore.self) private var store
    @State private var showSnoozed = false

    var body: some View {
        let pending = store.pendingAsks
        let snoozed = store.snoozedAsks
        if !pending.isEmpty || !snoozed.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Waiting on you", symbol: "hand.raised",
                              trailing: pending.isEmpty ? nil : AnyView(Text("\(pending.count)").font(.subheadline.monospacedDigit()).foregroundStyle(Color.pencil)))
                ForEach(pending) { AskCard(ask: $0) }
                if !snoozed.isEmpty {
                    Button { withAnimation(.snappy) { showSnoozed.toggle() } } label: {
                        Label("\(snoozed.count) set aside for later", systemImage: showSnoozed ? "chevron.down" : "chevron.right")
                            .font(.footnote).foregroundStyle(Color.pencil)
                    }
                    .buttonStyle(.plain)
                    if showSnoozed { ForEach(snoozed) { AskCard(ask: $0).opacity(0.75) } }
                }
            }
        }
    }
}

struct AskCard: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let ask: AskItem
    @State private var replying = false
    @State private var reply = ""

    var body: some View {
        Card {
            HStack(spacing: 6) {
                Image(systemName: ask.symbol)
                Text(ask.kindLabel.uppercased()).kerning(0.8)
                Spacer()
                if let until = ask.snoozedUntil, ask.isSnoozed() { Text("Back \(Fmt.dueText(until))") }
                else { Text(Fmt.ago(ask.createdAt)) }
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(ask.priority == "urgent" ? Color.red : theme.accentColor)
            Text(ask.title).font(.system(.headline, design: Theme.design)).padding(.top, 6)
            if let d = ask.draft {
                VStack(alignment: .leading, spacing: 2) {
                    if let to = d.to { Text("To \(to)").font(.caption).foregroundStyle(Color.pencil) }
                    if let s = d.subject { Text(s).font(.subheadline.weight(.medium)) }
                    Text(d.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.fieldBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 8)
            } else if let b = ask.body {
                Text(b).font(.subheadline).foregroundStyle(.secondary).padding(.top, 3)
            }
            if let url = ask.url { Link("Open link", destination: url).font(.footnote).padding(.top, 4) }
            buttons.padding(.top, 10)
            if replying {
                HStack {
                    TextField("Type your answer…", text: $reply, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(sendReply)
                    Button("Send", action: sendReply).disabled(reply.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.top, 8)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            if ask.isDraft {
                pill("Send", filled: true) { store.reviewing = ask }
                pill("Edit") { store.reviewing = ask }
            } else {
                ForEach(Array(ask.options.enumerated()), id: \.offset) { i, o in
                    pill(o, filled: i == 0) { store.answer(ask, choice: o, label: "Answered “\(o)”") }
                }
                Button { withAnimation(.snappy) { replying.toggle() } } label: {
                    Image(systemName: "text.bubble").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 11).padding(.vertical, 7)
                        .background(Color.cardBackground, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.rule, lineWidth: 0.75))
                }
                .buttonStyle(.plain).accessibilityLabel("Reply")
            }
            Spacer(minLength: 0)
            if !ask.isSnoozed() {
                Button("Later") { Task { await store.later(ask) } }.font(.subheadline).foregroundStyle(Color.pencil).buttonStyle(.plain)
            }
        }
    }

    private func pill(_ title: String, filled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
            .font(.subheadline.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .foregroundStyle(filled ? Color.white : Color.primary)
            .background(filled ? theme.accentColor : Color.cardBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? Color.clear : Color.rule, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private func sendReply() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.answer(ask, choice: nil, text: text, label: "Reply sent")
        reply = ""
        replying = false
    }
}

// MARK: - Draft review

/// Read the whole draft, change anything, then Send. Or tell Instinct what to change, or discard it.
struct DraftReviewSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let ask: AskItem
    @State private var subject = ""
    @State private var text = ""
    @State private var changes = ""
    @State private var confirmSend = false

    var body: some View {
        let d = ask.draft
        NavigationStack {
            FyrForm {
                Section {
                    if let to = d?.to { LabeledContent("To", value: to) }
                    TextField("Subject", text: $subject)
                    TextEditor(text: $text).frame(minHeight: 220).font(.body)
                } header: { Text(ask.title) } footer: {
                    if edited { Text("Edited: your version is what gets sent.") }
                }
                Section("Or ask your agent to change it") {
                    TextField("e.g. more formal, mention the doctor's note", text: $changes, axis: .vertical)
                    Button("Send back with these changes") {
                        store.answer(ask, choice: "revise", text: changes, label: "Sent back for changes")
                        dismiss()
                    }
                    .disabled(changes.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section {
                    Button("Discard draft", role: .destructive) {
                        store.answer(ask, choice: "discard", label: "Draft discarded")
                        dismiss()
                    }
                }
            }
            .groupedForm()
            .navigationTitle(d?.channel == "message" ? "Review message" : "Review email")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { confirmSend = true }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Send this \(d?.channel == "message" ? "message" : "email")\(d?.to.map { " to \($0)" } ?? "")?",
                                isPresented: $confirmSend, titleVisibility: .visible) {
                Button("Send") {
                    store.answer(ask, choice: "send", subject: edited ? subject : nil, body: edited ? text : nil,
                                 label: edited ? "Sending your edited version" : "Sending")
                    dismiss()
                }
            } message: { Text("Your agent sends it for you. You can undo for a few seconds.") }
            .onAppear {
                subject = d?.subject ?? ""
                text = d?.body ?? ""
            }
        }
        .notebookType()
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    private var edited: Bool { subject != (ask.draft?.subject ?? "") || text != (ask.draft?.body ?? "") }
}

// MARK: - Tell me when (under the capture box)

struct AlertsList: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let list = store.alerts.prefix(5)
        if !list.isEmpty {
            Divider().padding(.vertical, 8)
            ForEach(list) { a in
                HStack(spacing: 8) {
                    Image(systemName: a.isActive ? "bell.badge" : a.state == "fired" ? "bell.fill" : "bell.slash")
                        .foregroundStyle(a.isActive ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.text).lineLimit(1)
                        Text(status(a)).font(.caption).foregroundStyle(a.state == "fired" ? .green : .secondary)
                    }
                    Spacer()
                    if a.isActive {
                        Button { Task { await store.cancelAlert(a) } } label: { Image(systemName: "xmark").font(.caption2) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Stop watching")
                    }
                }
                .font(.subheadline).padding(.vertical, 2)
            }
        }
    }

    private func status(_ a: WatchAlert) -> String {
        switch a.state {
        case "fired": "Happened \(a.firedAt.map { Fmt.ago($0) } ?? "")"
        case "cancelled": a.agentNote ?? "Stopped"
        default: a.agentNote ?? "Your agent is watching"
        }
    }
}
