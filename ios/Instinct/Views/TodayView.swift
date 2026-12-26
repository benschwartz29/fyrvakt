import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header(now: context.date)
                        if let error = model.errorMessage { ErrorBanner(message: error) }
                        briefing
                        schedule(now: context.date)
                        dueSoon(now: context.date)
                        updates(now: context.date)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 32)
                }
            }
            .background(Color(.systemGroupedBackground))
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { LiveIndicator(lastSynced: model.lastSynced) }
            }
        }
    }

    // MARK: Sections

    private func header(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(greeting(now))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text(now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.largeTitle.bold())
        }
    }

    @ViewBuilder private var briefing: some View {
        let today = model.today
        VStack(alignment: .leading, spacing: 10) {
            Label("Briefing", systemImage: "sparkles")
                .font(.caption.weight(.bold))
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.85))
            Text(today?.headline ?? (model.today == nil ? "Syncing…" : "Instinct hasn't sent today's briefing yet."))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            if let summary = today?.summary {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.9))
            }
            if let updated = today?.updatedAt {
                Text("Updated \(updated.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [.indigo, Color(red: 0.12, green: 0.55, blue: 0.85)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    @ViewBuilder private func schedule(now: Date) -> some View {
        let items = model.today?.schedule ?? []
        if !items.isEmpty {
            SectionCard(title: "Schedule", systemImage: "calendar") {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 90) }
                    ScheduleRow(item: item, now: now)
                }
            }
        }
    }

    @ViewBuilder private func dueSoon(now: Date) -> some View {
        let endOfToday = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: now)!
        let due = model.todos.filter { !$0.done && ($0.dueAt.map { $0 <= endOfToday } ?? false) }
        if !due.isEmpty {
            SectionCard(title: "Due today", systemImage: "checklist") {
                ForEach(Array(due.prefix(6).enumerated()), id: \.element.id) { index, todo in
                    if index > 0 { Divider().padding(.leading, 44) }
                    TodoRow(todo: todo, now: now).padding(.vertical, 8)
                }
                if due.count > 6 {
                    Button("See all \(due.count)") { model.selectedTab = .todos }
                        .font(.subheadline)
                        .padding(.top, 6)
                }
            }
        }
    }

    @ViewBuilder private func updates(now: Date) -> some View {
        let updates = model.today?.updates ?? []
        VStack(alignment: .leading, spacing: 10) {
            Label("Live updates", systemImage: "dot.radiowaves.left.and.right")
                .font(.headline)
            if updates.isEmpty {
                Text("Nothing new. Instinct will post here when there's something you need to know.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(updates) { update in
                    UpdateCard(update: update, now: now)
                }
            }
        }
    }

    private func greeting(_ now: Date) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<23: "Good evening"
        default: "Up late"
        }
    }
}

// MARK: - Components

struct SectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage).font(.headline)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

struct ScheduleRow: View {
    let item: ScheduleItem
    let now: Date

    var body: some View {
        let happening = item.isHappening(now)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                if item.allDay {
                    Text("All day").font(.caption.weight(.semibold))
                } else if let start = item.start {
                    Text(start.formatted(date: .omitted, time: .shortened)).font(.subheadline.weight(.semibold))
                    if let end = item.end {
                        Text(end.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 78, alignment: .trailing)
            .monospacedDigit()

            RoundedRectangle(cornerRadius: 2)
                .fill(happening ? Color.green : Color.accentColor)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(.subheadline.weight(.semibold))
                    if happening {
                        Text("NOW")
                            .font(.caption2.weight(.heavy))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.2), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                if let location = item.location {
                    Label(location, systemImage: "mappin.and.ellipse").font(.caption).foregroundStyle(.secondary)
                }
                if let notes = item.notes {
                    Text(notes).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .opacity(item.isPast(now) ? 0.45 : 1)
    }
}

struct UpdateCard: View {
    @Environment(AppModel.self) private var model
    let update: LiveUpdate
    let now: Date
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: update.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(update.priority == .normal || update.priority == .low ? Color.accentColor : update.priority.color)
                .frame(width: 36, height: 36)
                .background((update.priority == .urgent ? Color.red : Color.accentColor).opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(update.title)
                        .font(.subheadline.weight(update.read ? .regular : .semibold))
                    Spacer(minLength: 8)
                    Text(update.createdAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if update.priority == .urgent || update.priority == .high {
                    Text(update.priority.label.uppercased())
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(update.priority.color)
                }
                if let body = update.body {
                    Text(body)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 3)
                }
                if expanded, let url = update.url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                    Link(destination: url) {
                        Label("Open link", systemImage: "arrow.up.right.square")
                    }
                    .font(.callout.weight(.medium))
                    .padding(.top, 4)
                }
            }
            if !update.read {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8).padding(.top, 6)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            if update.priority == .urgent && !update.read {
                RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.red.opacity(0.5), lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy) { expanded.toggle() }
            Task { await model.markRead(update) }
        }
    }
}
