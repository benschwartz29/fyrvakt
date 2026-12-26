import CoreLocation
import MapKit
import SwiftUI

/// Austin's MetroRail Red Line: pick a station (the nearest is first), see the next trains each way with how
/// late or early they're running, or browse the whole day's timetable.
struct RailScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var line: RailLine?
    @State private var slug: String?
    @State private var direction: Direction = .both
    @State private var board: RailBoard?
    @State private var day: RailDay?
    @State private var showDay = false
    @State private var loading = true
    @State private var failed = false
    @State private var now = Date.now

    private enum Direction: String, CaseIterable, Identifiable {
        case both, north, south
        var id: String { rawValue }
        var label: String { self == .both ? "Both ways" : self == .north ? "To Leander" : "To Downtown" }
        var query: String? { self == .both ? nil : rawValue }
    }

    private var me: CLLocation? { store.location.last }
    private let lineColor = Color(red: 0.89, green: 0.137, blue: 0.10)

    /// Stations nearest first when we know where you are; otherwise the line's own order.
    private var stations: [RailStation] {
        guard let line else { return [] }
        guard let me else { return line.stations }
        return line.stations.sorted { distance(to: $0) < distance(to: $1) }
    }

    private func distance(to s: RailStation) -> Double {
        me?.distance(from: CLLocation(latitude: s.lat, longitude: s.lon)) ?? .infinity
    }

    private var current: RailStation? { stations.first { $0.slug == slug } ?? stations.first }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if line == nil {
                        if failed {
                            Text("Couldn't load the train times. Check your connection and try again.")
                                .font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil).multilineTextAlignment(.center)
                                .padding(16).frame(maxWidth: .infinity).paperCard()
                            Button("Try again") { Task { await start() } }.buttonStyle(.bordered)
                        } else {
                            ProgressView().padding(.top, 40)
                        }
                    } else {
                        stationPicker
                        if let s = current { stationHeader(s) }
                        Picker("Direction", selection: $direction) {
                            ForEach(Direction.allCases) { d in Text(d.label).tag(d) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        if showDay { dayList } else { nextTrains }
                        Button { showDay.toggle(); if showDay { Task { await loadDay() } } } label: {
                            Label(showDay ? "Back to next trains" : "Full timetable for today", systemImage: showDay ? "clock" : "list.bullet")
                                .font(.system(.subheadline, design: Theme.design).weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        footer
                    }
                }
                .padding(.vertical, 12)
            }
            .background(Color.groupedBackground.ignoresSafeArea())
            .navigationTitle("Red Line")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .notebookType()
        .task { await start() }
        // A fresh board every 30 seconds while this is on screen, and the minutes tick between.
        .task(id: "\(slug ?? "")|\(direction.rawValue)") {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                now = .now
                await loadBoard()
            }
        }
        .onChange(of: slug) { _, _ in day = nil; Task { await loadBoard(); if showDay { await loadDay() } } }
        .onChange(of: direction) { _, _ in Task { await loadBoard() } }
    }

    // MARK: Pieces

    private var stationPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(stations.enumerated()), id: \.element.id) { i, s in
                        let on = s.slug == (current?.slug ?? "")
                        Button { slug = s.slug } label: {
                            VStack(spacing: 1) {
                                Text(s.name).font(.system(.subheadline, design: Theme.design).weight(.semibold))
                                if me != nil, i == 0 {
                                    Text("Nearest").font(.system(size: 10, design: Theme.design)).textCase(.uppercase).tracking(0.6)
                                } else if me != nil {
                                    Text(Self.miles(distance(to: s))).font(.system(size: 10, design: Theme.design)).foregroundStyle(on ? Color.white.opacity(0.85) : Color.pencil)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(on ? theme.accentColor : Color.cardBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? Color.clear : Color.rule, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .id(s.slug)
                    }
                }
                .padding(.horizontal)
            }
            .onChange(of: slug) { _, new in if let new { withAnimation { proxy.scrollTo(new, anchor: .center) } } }
        }
    }

    private func stationHeader(_ s: RailStation) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "tram.fill").font(.system(size: 15)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(lineColor, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("\(s.name) Station").font(.system(.headline, design: Theme.design))
                if me != nil { Text("\(Self.miles(distance(to: s))) from you").font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil) }
            }
            Spacer()
            #if os(iOS)
            Button { point(to: s) } label: { Image(systemName: "location.north.line.fill") }
                .buttonStyle(.bordered).accessibilityLabel("Point the way to \(s.name) Station")
            #endif
            Button { walk(to: s) } label: { Image(systemName: "figure.walk") }
                .buttonStyle(.bordered).accessibilityLabel("Walking directions to \(s.name) Station")
        }
        .padding(12).paperCard().padding(.horizontal)
    }

    private var nextTrains: some View {
        VStack(spacing: 0) {
            let list = board?.departures.items ?? []
            if board == nil && loading {
                ProgressView().padding(24)
            } else if list.isEmpty {
                Text(board?.covered == false ? "The timetable I have ends \(line?.validUntil ?? "soon"), so there are no trains to show." : "No more trains from here today.")
                    .font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil).multilineTextAlignment(.center).padding(20)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, d in
                    if i > 0 { Divider().overlay(Color.rule) }
                    DepartureRow(departure: d, now: now, first: i == 0, accent: theme.accentColor)
                }
            }
        }
        .frame(maxWidth: .infinity).paperCard().padding(.horizontal)
    }

    private var dayList: some View {
        VStack(spacing: 0) {
            let trains = (day?.trains.items ?? []).filter { direction == .both || $0.direction == direction.rawValue }
            if day == nil {
                ProgressView().padding(24)
            } else if trains.isEmpty {
                Text(day?.inTimetable == false ? "No timetable for today." : "No trains at this station in that direction today.")
                    .font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil).padding(20)
            } else {
                let nextId = trains.first { $0.time > now }?.id
                ForEach(Array(trains.enumerated()), id: \.element.id) { i, t in
                    if i > 0 { Divider().overlay(Color.rule) }
                    HStack {
                        Text(Fmt.time(t.time)).font(.system(.body, design: Theme.design).weight(t.id == nextId ? .semibold : .regular)).monospacedDigit()
                        Spacer()
                        Text("to \(t.headsign)").font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil)
                        if t.id == nextId { Text("NEXT").font(.system(size: 10, weight: .bold, design: Theme.design)).foregroundStyle(theme.accentColor) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .opacity(t.time < now ? 0.4 : 1)
                }
            }
        }
        .frame(maxWidth: .infinity).paperCard().padding(.horizontal)
    }

    private var footer: some View {
        VStack(spacing: 3) {
            if let b = board, !b.liveFeed {
                Label("Live delays aren't available right now. Showing the timetable.", systemImage: "wifi.slash")
            } else {
                Text("Times from Capital Metro, live where it reports them.")
            }
        }
        .font(.system(.footnote, design: Theme.design).italic()).foregroundStyle(Color.pencil).multilineTextAlignment(.center).padding(.horizontal, 24)
    }

    // MARK: Loading

    private func start() async {
        failed = false
        loading = true
        if line == nil { line = await store.railStations() }
        guard line != nil else { failed = true; loading = false; return }
        // Wait briefly for a first fix so "nearest" is right, without holding the screen up.
        if store.location.last == nil, store.location.status != .notDetermined, !store.location.denied { _ = await store.location.current(timeout: 3) }
        if slug == nil { slug = stations.first?.slug }
        await loadBoard()
    }

    private func loadBoard() async {
        guard let s = current else { return }
        let b = await store.railBoard(s.slug, direction: direction.query, limit: 8)
        // Ignore an answer that arrived after you moved on to another station.
        guard s.slug == current?.slug else { return }
        if let b { board = b }
        now = .now
        loading = false
    }

    private func loadDay() async {
        guard let s = current else { return }
        let d = await store.railDay(s.slug, date: Fmt.localDate())
        guard s.slug == current?.slug else { return }
        day = d
    }

    // MARK: Actions

    private func walk(to s: RailStation) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: s.coordinate))
        item.name = "\(s.name) Station"
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }

    #if os(iOS)
    private func point(to s: RailStation) {
        let target = CompassGuide.Target(id: "rail-\(s.slug)", name: "\(s.name) Station", subtitle: "Red Line", lat: s.lat, lon: s.lon, symbol: "tram.fill")
        // The Map tab opens its compass sheet when the compass is running.
        if CompassGuide.shared.start(target) == nil { store.openCompass = true; store.tab = .map; dismiss() }
    }
    #endif

    private static func miles(_ m: Double) -> String {
        guard m.isFinite else { return "" }
        let miles = m / 1609.34
        if Locale.current.measurementSystem == .metric { return m < 950 ? "\(Int((m / 10).rounded()) * 10) m" : String(format: "%.1f km", m / 1000) }
        return miles < 0.2 ? "\(Int((m * 3.281 / 50).rounded()) * 50) ft" : String(format: "%.1f mi", miles)
    }
}

private struct DepartureRow: View {
    let departure: RailDeparture
    let now: Date
    let first: Bool
    let accent: Color

    private var minutes: Int { max(0, Int((departure.expected.timeIntervalSince(now) / 60).rounded(.up))) }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("to \(departure.headsign)").font(.system(.headline, design: Theme.design))
                HStack(spacing: 6) {
                    Text(Fmt.time(departure.expected)).monospacedDigit()
                    status
                }
                .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                // Under an hour and a half it's minutes; further out, hours and minutes read better than "236".
                Text(minutes == 0 ? "Now" : minutes < 90 ? "\(minutes)" : "\(minutes / 60)h \(String(format: "%02d", minutes % 60))")
                    .font(.system(size: first ? 30 : 24, weight: .semibold, design: Theme.design)).monospacedDigit()
                    .foregroundStyle(first ? accent : Color.primary)
                if minutes > 0 && minutes < 90 { Text("min").font(.system(.caption, design: Theme.design)).foregroundStyle(Color.pencil) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        if let late = departure.lateMinutes {
            if late >= 2 { Text("\(late) min late").foregroundStyle(.red) }
            else if late <= -2 { Text("\(-late) min early").foregroundStyle(.green) }
            else { Text("On time").foregroundStyle(.green) }
        } else {
            Text("Scheduled")
        }
    }
}
