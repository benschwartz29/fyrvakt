import SwiftUI

struct WeekScreen: View {
    @Environment(AppStore.self) private var store
    @State private var loading = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                let now = ctx.date
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        nav
                        if let e = store.error { ErrorBanner(text: e) }
                        if let w = store.week {
                            ForEach(w.days) { d in DayCard(day: d, now: now) }
                            if w.days.allSatisfy({ $0.schedule.isEmpty }) && dueThisWeek(w).isEmpty {
                                ContentUnavailableView("A quiet week", systemImage: "calendar", description: Text("Your agent hasn't shared anything for these days yet."))
                            }
                        } else {
                            ProgressView("Loading your week…").frame(maxWidth: .infinity).padding(.top, 60)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .background(ThemedBackground())
                .refreshable { await store.loadWeek() }
            }
            .navigationTitle("Week")
            .task { if store.week == nil { await store.loadWeek(Fmt.localDate()) } }
        }
    }

    private var nav: some View {
        HStack {
            Button { go(store.week?.prev) } label: { Image(systemName: "chevron.left") }
                .disabled(store.week?.prev == nil || loading).accessibilityLabel("Previous week")
            Spacer()
            VStack(spacing: 2) {
                Text(rangeText).font(.headline)
                if let s = store.week?.start, s != thisWeekStart {
                    Button("Back to this week") { go(Fmt.localDate()) }.font(.caption)
                }
            }
            Spacer()
            Button { go(store.week?.next) } label: { Image(systemName: "chevron.right") }
                .disabled(store.week?.next == nil || loading).accessibilityLabel("Next week")
        }
        .font(.title3.weight(.semibold))
        .padding(.vertical, 6)
    }

    private var thisWeekStart: String? {
        // The bridge snaps any date to its week; compare by whether today falls in the loaded days.
        store.week?.days.contains { $0.date == Fmt.localDate() } == true ? store.week?.start : nil
    }

    private var rangeText: String {
        guard let days = store.week?.days, let f = days.first.flatMap({ DayCard.date($0.date) }), let l = days.last.flatMap({ DayCard.date($0.date) }) else { return "This week" }
        return "\(f.formatted(.dateTime.month(.abbreviated).day())) – \(l.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func go(_ start: String?) {
        guard let start else { return }
        loading = true
        Task {
            await store.loadWeek(start)
            loading = false
        }
    }

    private func dueThisWeek(_ w: WeekData) -> [TodoItem] {
        let dates = Set(w.days.map(\.date))
        return store.todos.filter { !$0.done && ($0.dueAt.map { dates.contains(Fmt.localDate($0)) } ?? false) }
    }
}

private struct DayCard: View {
    @Environment(AppStore.self) private var store
    let day: DayData
    let now: Date

    static func date(_ s: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    var body: some View {
        let d = Self.date(day.date)
        let isToday = day.date == Fmt.localDate(now)
        let isPast = d.map { Calendar.current.startOfDay(for: now) > $0 } ?? false
        let due = store.todos.filter { !$0.done && ($0.dueAt.map { Fmt.localDate($0) == day.date } ?? false) }.sorted { $0.dueAt! < $1.dueAt! }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(d?.formatted(.dateTime.weekday(.wide)) ?? day.date).font(.headline)
                Text(d?.formatted(.dateTime.month(.abbreviated).day()) ?? "").foregroundStyle(.secondary)
                if isToday { Text("TODAY").font(.caption2.weight(.heavy)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2).background(.tint, in: Capsule()) }
                Spacer()
                let n = day.schedule.count
                if n > 0 { Text("\(n) event\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary) }
                if !isPast, let d {
                    Button { store.editing = TodoDraft(dueOn: d) } label: { Image(systemName: "plus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Add a to-do due \(d.formatted(.dateTime.weekday(.wide)))")
                }
            }
            if day.schedule.isEmpty && due.isEmpty {
                Text("Nothing planned").font(.subheadline).foregroundStyle(.tertiary)
            }
            if !day.schedule.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(day.schedule.enumerated()), id: \.element.id) { i, ev in
                        if i > 0 { Divider().padding(.leading, 96) }
                        ScheduleRow(event: ev, now: now)
                    }
                }
            }
            if !due.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(due) { t in
                        HStack(spacing: 8) {
                            Image(systemName: "checklist").foregroundStyle(Fmt.dueColor(t, now: now))
                            Text(t.title).lineLimit(1)
                            Spacer()
                            Text(Fmt.time(t.dueAt!)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.subheadline)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(14)
        .paperCard()
        .overlay { if isToday { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.tint.opacity(0.6), lineWidth: 1.5) } }
        .opacity(isPast ? 0.6 : 1)
    }
}
