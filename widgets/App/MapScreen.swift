import MapKit
import SwiftUI

/// Finds coordinates for schedule locations with Apple's search, kept near you (or home) so a vague
/// name like "Main St" never lands on another continent.
@MainActor
@Observable
final class PlaceResolver {
    private(set) var coords: [String: CLLocationCoordinate2D] = [:]
    private var tried: Set<String> = []
    /// Places you taught the app ("LSC" → that building), from your saved places' other names.
    private(set) var taught: [String: CLLocationCoordinate2D] = [:]

    /// "LSC 121" → "lsc", "Room 204, Cobb Hall" → "cobb hall": the building, without rooms and floors.
    /// A street address ("1 S State St") keeps its number, so one taught spot can't take over a whole street.
    static func buildingKey(_ text: String) -> String {
        let skip: Set<String> = ["room", "rm", "floor", "fl", "suite", "ste", "level", "lvl", "the"]
        let words = text.lowercased()
            .replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ")
            .map(String.init)
        if let first = words.first, first.allSatisfy(\.isNumber) { return words.joined(separator: " ") }
        return words.filter { w in !skip.contains(w) && !w.contains(where: \.isNumber) }.joined(separator: " ")
    }

    /// Online or unknown: "Zoom", a Teams link, "TBD". Never searched for on the map, and never asked "Where is this?".
    static func isPlaceless(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("http") || t.contains("www.") || t.contains(".com/") { return true }
        let words = Set(t.replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression).split(separator: " ").map(String.init))
        let online: Set<String> = ["zoom", "teams", "meet", "online", "remote", "virtual", "tbd", "tba", "webex", "facetime", "discord", "call", "phone"]
        return !words.isDisjoint(with: online)
    }

    /// Words too general to stand for one building on their own.
    private static let generic: Set<String> = ["lab", "office", "hall", "building", "classroom", "center", "centre", "library", "room", "online", "zoom", "tbd"]

    /// The building ("lsc") and the whole place name ("lsc 121"), whichever are specific enough to match on.
    static func keys(_ text: String) -> [String] {
        let full = text.lowercased().replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        var out: [String] = []
        for k in [buildingKey(text), full] where !k.isEmpty && !generic.contains(k) && !out.contains(k) { out.append(k) }
        return out
    }

    func learn(_ places: [MapPlaceItem]) {
        var map: [String: CLLocationCoordinate2D] = [:]
        for p in places where p.kind == "place" {
            for a in p.aliases { for k in Self.keys(a) { map[String(k.prefix(60))] = p.coordinate } }
        }
        taught = map
    }

    func destination(for e: EventItem) -> Destination {
        Destination(name: e.location ?? e.title, coordinate: coordinate(for: e), address: e.location)
    }

    func coordinate(for e: EventItem) -> CLLocationCoordinate2D? {
        if let lat = e.lat, let lon = e.lon { return .init(latitude: lat, longitude: lon) }
        guard let loc = e.location, !Self.isPlaceless(loc) else { return nil }
        // What you taught it beats a guess from search.
        for k in Self.keys(loc) { if let c = taught[String(k.prefix(60))] { return c } }
        return coords[loc]
    }

    /// Today's events still to come with a real place that couldn't be found on the map.
    func unplaced(_ events: [EventItem], now: Date = .now) -> [EventItem] {
        events.filter { e in
            !e.allDay && (e.effectiveEnd ?? .distantFuture) > now && coordinate(for: e) == nil
                && !(e.location.map(Self.isPlaceless) ?? true)
        }
    }

    func resolve(_ events: [EventItem], near me: CLLocation?, home: HomePlace?) async {
        // Without a spot to search near, "Library" could match one on another continent: wait.
        guard let anchor = me?.coordinate ?? home.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }) else { return }
        for e in events where e.lat == nil {
            guard let raw = e.location, case let loc = raw.trimmingCharacters(in: .whitespaces), !loc.isEmpty, !tried.contains(raw),
                  !Self.isPlaceless(loc) else { continue }
            tried.insert(raw)
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = loc
            req.region = MKCoordinateRegion(center: anchor, latitudinalMeters: 60_000, longitudinalMeters: 60_000)
            guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else {
                tried.remove(raw) // offline or throttled: try again next time
                continue
            }
            let c = item.placemark.coordinate
            let d = CLLocation(latitude: c.latitude, longitude: c.longitude).distance(from: CLLocation(latitude: anchor.latitude, longitude: anchor.longitude))
            if d > 80_000 { continue }
            coords[raw] = c
        }
    }
}

enum NearbyCategory: String, CaseIterable, Identifiable {
    case coffee, food, study, groceries, pharmacy, atm, transit, parking, gas
    var id: Self { self }
    var label: String { self == .atm ? "ATM" : self == .study ? "Study spots" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .coffee: "cup.and.saucer.fill"
        case .food: "fork.knife"
        case .study: "books.vertical.fill"
        case .groceries: "cart.fill"
        case .gas: "fuelpump.fill"
        case .pharmacy: "cross.case.fill"
        case .atm: "banknote.fill"
        case .transit: "tram.fill"
        case .parking: "parkingsign"
        }
    }
    var categories: [MKPointOfInterestCategory] {
        switch self {
        case .coffee: [.cafe]
        case .food: [.restaurant, .bakery]
        case .study: [.library, .university]
        case .groceries: [.foodMarket]
        case .gas: [.gasStation, .evCharger]
        case .pharmacy: [.pharmacy]
        case .atm: [.atm, .bank]
        case .transit: [.publicTransport]
        case .parking: [.parking]
        }
    }
    /// What a quick stop here usually takes.
    var stayMinutes: Int {
        switch self {
        case .coffee, .pharmacy: 10
        case .food, .groceries: 25
        case .study: 45
        case .atm, .gas: 5
        case .transit, .parking: 0
        }
    }
}

// MARK: - Everything that can be on the map

/// One thing on the map: a stop on today's route, Home, a saved place, where you parked, a pin from
/// Instinct, a search result, or an errand stop.
struct MapThing: Identifiable, Hashable {
    enum Kind { case stop, home, saved, parking, agent, result, errand }
    let id: String
    let kind: Kind
    let name: String
    var subtitle: String?
    let coordinate: CLLocationCoordinate2D
    var symbol: String
    var tint: Color
    var number: Int?
    var event: EventItem?
    var place: MapPlaceItem?
    var item: MKMapItem?
    var note: String?

    static func == (a: MapThing, b: MapThing) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var destination: Destination { Destination(name: name, coordinate: coordinate, address: place?.address ?? event?.location ?? item?.placemark.title) }
}

enum MapMode: String, CaseIterable, Identifiable {
    case today, explore, saved
    var id: Self { self }
    var label: String { rawValue.capitalized }
    var symbol: String { self == .today ? "point.topleft.down.to.point.bottomright.curvepath" : self == .explore ? "magnifyingglass" : "star" }
}

// MARK: - The Map tab

struct MapScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaceResolver.self) private var places
    @Environment(ThemeStore.self) private var theme
    private var times: TravelTimes { .shared }
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var mode: MapMode = .today
    @State private var selectedId: String?
    @State private var now = Date.now
    @State private var visible: MKCoordinateRegion?
    @State private var travel = Prefs.travel
    // Explore
    @State private var category: NearbyCategory?
    @State private var results: [MapThing] = []
    @State private var query = ""
    @State private var searching = false
    // Today
    @State private var focusedLeg: String?
    @State private var gap: GapState?
    @State private var gapSearch: Task<Void, Never>?
    @State private var errandStops: [ErrandStop] = []
    // Saving
    @State private var newSpot: NewSpot?
    @State private var showCompass = false
    @State private var showTrains = false
    @State private var message: String?
    @State private var conditions: Conditions?
    @State private var lime = LimeLayer()
    /// "Where is this?": the event you're placing by moving the map under the crosshair.
    @State private var teaching: EventItem?
    /// Where the crosshair is on screen, and how to turn a screen point into a map coordinate.
    @State private var crossPoint: CGPoint?
    @State private var pointToCoordinate: ((CGPoint) -> CLLocationCoordinate2D?)?
    @State private var framedDay = false

    struct GapState: Equatable {
        var legId: String
        var stay: Int
        var category: NearbyCategory
        var found: [MapThing] = []
        var searching = false
        /// There's no longer time for any stop before the next thing.
        var noTime = false
    }

    struct ErrandStop: Identifiable, Hashable {
        let errand: Errand
        let thing: MapThing
        /// Extra minutes this stop adds to the trip.
        let detour: TimeInterval
        var id: String { errand.id }
    }

    struct NewSpot: Identifiable {
        let id = UUID()
        var coordinate: CLLocationCoordinate2D
        var label: String
        var parking: Bool
        var address: String?
    }

    // MARK: Derived

    private var plan: (stops: [DayStop], legs: [DayLeg]) {
        DayPlan.build(now: now, me: store.location.last, home: store.settings?.home, events: store.today?.schedule ?? []) { places.coordinate(for: $0) }
    }

    private var savedThings: [MapThing] {
        store.mapPlaces.filter { ($0.expiresAt ?? .distantFuture) > now }.map { p in
            let kind: MapThing.Kind = p.isParking ? .parking : p.fromAgent ? .agent : .saved
            let tint: Color = agentColor(p.color) ?? (p.isParking ? .blue : p.fromAgent ? theme.accentColor : Color.pencil)
            let sub: String? = p.isParking ? "Parked \(Fmt.ago(p.createdAt))" : p.fromAgent ? "From your agent" : p.address
            return MapThing(id: "mp-\(p.id)", kind: kind, name: p.label, subtitle: sub, coordinate: p.coordinate, symbol: p.glyph, tint: tint, place: p, note: p.note)
        }
    }

    private var homeThing: [MapThing] {
        guard let h = store.settings?.home else { return [] }
        return [MapThing(id: "home", kind: .home, name: h.label.isEmpty ? "Home" : h.label, subtitle: h.address,
                         coordinate: .init(latitude: h.lat, longitude: h.lon), symbol: "house.fill", tint: .green)]
    }

    private func stopThings(_ stops: [DayStop]) -> [MapThing] {
        stops.filter { $0.kind == .event }.map { s in
            MapThing(id: s.id, kind: .stop, name: s.name, subtitle: s.subtitle, coordinate: s.coordinate, symbol: "calendar",
                     tint: s.event?.kind.color ?? theme.accentColor, number: s.number, event: s.event)
        }
    }

    private func everything(_ stops: [DayStop]) -> [MapThing] {
        var list = homeThing + savedThings
        if mode == .today { list += stopThings(stops) + errandStops.map(\.thing) + (gap?.found ?? []) }
        if mode == .explore { list += stopThings(stops) + results }
        return list
    }

    private func thing(_ id: String?, in list: [MapThing]) -> MapThing? {
        guard let id else { return nil }
        return list.first { $0.id == id }
    }

    // MARK: Body

    var body: some View {
        let p = plan
        let all = everything(p.stops)
        let selected = thing(selectedId, in: all)
        NavigationStack {
            MapReader { proxy in
                Map(position: $camera, selection: $selectedId) {
                    UserAnnotation()
                    if mode == .today { routeLayer(p.legs) }
                    if let g = gap, let leg = p.legs.first(where: { $0.id == g.legId }), let zone = zone(for: leg, g) {
                        MapPolygon(coordinates: zone)
                            .foregroundStyle(theme.accentColor.opacity(0.12))
                            .stroke(theme.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    }
                    ForEach(all) { t in marker(t) }
                    if lime.on && mode == .explore {
                        ForEach(lime.nearby) { v in
                            Annotation("", coordinate: v.coordinate, anchor: .center) { LimeDot(range: v.rangeMeters) }
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                    MapScaleView()
                }
                .onMapCameraChange(frequency: .onEnd) { visible = $0.region }
                // Hold anywhere (without moving) to save that spot.
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.6).sequenced(before: DragGesture(minimumDistance: 0)).onEnded { value in
                        if case .second(true, let drag?) = value, hypot(drag.translation.width, drag.translation.height) < 12,
                           let c = proxy.convert(drag.location, from: .local) {
                            newSpot = NewSpot(coordinate: c, label: "", parking: false)
                        }
                    }
                )
                .onAppear { pointToCoordinate = { proxy.convert($0, from: .global) } }
            }
            .overlay {
                if teaching != nil {
                    Crosshair().allowsHitTesting(false)
                        .background(GeometryReader { g in
                            Color.clear
                                .onAppear { crossPoint = CGPoint(x: g.frame(in: .global).midX, y: g.frame(in: .global).midY) }
                                .onChange(of: g.frame(in: .global)) { _, f in crossPoint = CGPoint(x: f.midX, y: f.midY) }
                        })
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomPanel(p, selected) }
            .navigationTitle("Map")
            .inlineTitle()
            .placeSearch(text: $query, prompt: "Search places")
            .onSubmit(of: .search) { mode = .explore; Task { await search(text: query) } }
            .task(id: "\(store.today?.schedule.map(\.id).joined() ?? "")|\(store.settings?.home?.address ?? "")|\(store.location.last != nil)") {
                if store.location.last == nil { _ = await store.location.current(timeout: 8) }
                await places.resolve(store.today?.schedule ?? [], near: store.location.last, home: store.settings?.home)
            }
            .task {
                // Keep "now" (and with it spare times and the starting point) fresh.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    now = .now
                    if store.location.status != .notDetermined, !store.location.denied { _ = await store.location.current(timeout: 5) }
                }
            }
            .task(id: legKey(p.legs)) {
                if mode == .today, !p.legs.isEmpty, !framedDay {
                    framedDay = true
                    frame(p.stops.map(\.coordinate), padding: 1.35)
                }
                prefetch(p.legs)
                await TravelSync.run(store: store, places: places, mode: travel)
            }
            .task {
                // Weather and CTA alerts where you are (or where your day starts), refreshed every 10 minutes.
                while !Task.isCancelled {
                    if let c = store.location.last?.coordinate ?? plan.stops.first?.coordinate { conditions = await store.conditions(near: c) ?? conditions }
                    try? await Task.sleep(for: .seconds(600))
                }
            }
            .task(id: lime.on) { if lime.on { await lime.refresh(around: visible?.center ?? store.location.last?.coordinate) } }
            .onChange(of: visible.map { String(format: "%.3f,%.3f", $0.center.latitude, $0.center.longitude) }) {
                if lime.on { Task { await lime.refresh(around: visible?.center) } }
            }
            .onChange(of: store.mapPlaces, initial: true) { _, list in places.learn(list) }
            .task(id: errandKey(p.legs)) { await findErrandStops(p.legs) }
            .onChange(of: selectedId) { _, id in
                guard let t = thing(id, in: everything(plan.stops)), let me = store.location.last else { return }
                times.prefetch(TravelMode.allCases.map { (DayPlan.rounded(me.coordinate), t.coordinate, $0) })
            }
            .sheet(item: $newSpot) { spot in SaveSpotSheet(spot: spot).sheetSize() }
            .sheet(isPresented: $showTrains) { RailScreen().sheetSize() }
            #if os(iOS)
            .sheet(isPresented: $showCompass) { CompassSheet().presentationDetents([.large]) }
            .onChange(of: store.openCompass, initial: true) { _, open in
                guard open else { return }
                store.openCompass = false
                if CompassGuide.shared.isGuiding { showCompass = true }
            }
            #endif
            .alert("Couldn't do that", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
            .overlay { if searching { ProgressView().padding(14).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        }
    }

    // MARK: Map content

    @MapContentBuilder
    private func routeLayer(_ legs: [DayLeg]) -> some MapContent {
        ForEach(legs) { leg in
            let focused = leg.id == (focusedLeg ?? legs.first?.id)
            let color = theme.accentColor.opacity(focused ? 0.95 : 0.45)
            if travel != .transit, let line = times.route(leg.from.coordinate, leg.to.coordinate, travel) {
                MapPolyline(line).stroke(color, style: StrokeStyle(lineWidth: focused ? 5 : 3, lineCap: .round, lineJoin: .round))
            } else {
                // Transit (and anything not routed yet): a dashed line straight between the stops.
                MapPolyline(coordinates: [leg.from.coordinate, leg.to.coordinate])
                    .stroke(color, style: StrokeStyle(lineWidth: focused ? 4 : 2.5, lineCap: .round, dash: [2, 7]))
            }
        }
    }

    @MapContentBuilder
    private func marker(_ t: MapThing) -> some MapContent {
        switch t.kind {
        case .stop:
            Annotation(t.name, coordinate: t.coordinate, anchor: .bottom) {
                NumberTag(number: t.number ?? 0, tint: t.tint, selected: selectedId == t.id)
            }
            .tag(t.id)
        case .parking:
            Annotation(t.name, coordinate: t.coordinate, anchor: .bottom) {
                Text("P").font(.system(size: 15, weight: .bold, design: Theme.design)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(Color.blue, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white, lineWidth: 2))
                    .shadow(radius: 2, y: 1)
            }
            .tag(t.id)
        case .agent:
            Annotation(t.name, coordinate: t.coordinate, anchor: .bottom) { PaperTag(text: t.name, symbol: t.symbol, tint: t.tint) }
                .tag(t.id)
        default:
            Marker(t.name, systemImage: t.symbol, coordinate: t.coordinate).tint(t.tint).tag(t.id)
        }
    }

    private func zone(for leg: DayLeg, _ g: GapState) -> [CLLocationCoordinate2D]? {
        guard let arrive = leg.arriveBy else { return nil }
        let budget = arrive.timeIntervalSince(max(now, leg.departAfter)) - 3 * 60
        return StopZone.ellipse(from: leg.from.coordinate, to: leg.to.coordinate, budget: budget, stay: Double(g.stay) * 60)
    }

    // MARK: Top bar: mode and categories

    private var topBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Picker("Map", selection: $mode) {
                    ForEach(MapMode.allCases) { m in Text(m.label).tag(m) }
                }
                .pickerStyle(.segmented)
                sideButtons
            }
            .padding(.horizontal)
            .onChange(of: mode) { _, m in
                selectedId = nil
                if m != .today { gap = nil }
                if m != .explore { lime.on = false }
                if m == .today {
                    let stops = plan.stops
                    if stops.count > 1 { frame(stops.map(\.coordinate), padding: 1.35) } else { withAnimation { camera = .userLocation(fallback: .automatic) } }
                }
            }
            #if os(iOS)
            if CompassGuide.shared.isGuiding, let name = CompassGuide.shared.target?.name {
                Button { showCompass = true } label: {
                    Label("Pointing to \(name)", systemImage: "location.north.line.fill")
                        .font(.system(.footnote, design: Theme.design).weight(.semibold)).lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .foregroundStyle(.white).background(theme.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            #endif
            if mode == .today, let c = conditions {
                ConditionsLine(conditions: c).padding(.horizontal)
            }
            if mode == .explore {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Chip(label: "Limes", symbol: "scooter", on: lime.on) { lime.on.toggle() }
                        ForEach(NearbyCategory.allCases) { c in
                            Chip(label: c.label, symbol: c.symbol, on: category == c) {
                                if category == c { category = nil; results = []; return }
                                category = c
                                Task { await search(category: c) }
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: Side buttons: park here, save this spot

    private var sideButtons: some View {
        HStack(spacing: 6) {
            RoundButton(symbol: "tram.fill", label: "Train times") { showTrains = true }
            RoundButton(symbol: "parkingsign", label: "Park here") { Task { await saveHere(parking: true) } }
            RoundButton(symbol: "mappin.and.ellipse", label: "Save this spot") { Task { await saveHere(parking: false) } }
        }
    }

    /// Saves where you are now, with a fresh location (an old one could be where you were before a drive).
    private func saveHere(parking: Bool) async {
        if store.location.denied {
            return message = parking ? "Turn on location for Fyrvakt in Settings so it knows where you parked."
                : "Turn on location for Fyrvakt in Settings, or hold anywhere on the map to save that spot."
        }
        guard let fix = await store.location.current(timeout: 8), -fix.timestamp.timeIntervalSinceNow < 30 else {
            return message = "Couldn't find where you are just now. Try again in a moment, or hold on the map to save a spot."
        }
        newSpot = NewSpot(coordinate: fix.coordinate, label: parking ? "Parked here" : "", parking: parking)
    }

    // MARK: Bottom panel

    @ViewBuilder
    private func bottomPanel(_ p: (stops: [DayStop], legs: [DayLeg]), _ selected: MapThing?) -> some View {
        Group {
            if let e = teaching {
                TeachCard(event: e, onCancel: { teaching = nil }) { await teach(e) }
            } else if let t = selected {
                ThingCard(thing: t, times: times, defaultMode: travel, conditions: conditions, lime: lime,
                          onClose: { selectedId = nil }, onCompass: pointTheWay, onError: { message = $0 })
                    .id(t.id)
            } else {
                switch mode {
                case .today: todayPanel(p)
                case .explore: exploreHint
                case .saved: SavedList(things: savedThings + homeThing) { selectedId = $0.id; focus($0.coordinate) }
                }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .frame(maxWidth: 680)
    }

    @ViewBuilder
    private func todayPanel(_ p: (stops: [DayStop], legs: [DayLeg])) -> some View {
        if let g = gap, let leg = p.legs.first(where: { $0.id == g.legId }) {
            GapCard(leg: leg, state: Binding(get: { gap ?? g }, set: { gap = $0 }), now: now, onPick: { selectedId = $0.id },
                    onClose: { gapSearch?.cancel(); gap = nil }) { runGapSearch(leg) }
        } else if p.legs.isEmpty && places.unplaced(store.today?.schedule ?? [], now: now).isEmpty {
            EmptyDayCard(errands: errandStops, hasHome: store.settings?.home != nil, denied: store.location.denied,
                         hasEvents: !(store.today?.schedule.filter { !$0.allDay }.isEmpty ?? true)) { selectedId = $0.id; focus($0.coordinate) }
        } else {
            VStack(spacing: 8) {
                if let e = places.unplaced(store.today?.schedule ?? [], now: now).first {
                    Button { startTeaching(e) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "mappin.and.ellipse").foregroundStyle(theme.accentColor)
                            Text("Where is \(e.location ?? e.title)?").lineLimit(1)
                            Spacer(minLength: 4)
                            Text("Show me").foregroundStyle(theme.accentColor)
                        }
                        .font(.system(.footnote, design: Theme.design))
                        .padding(.horizontal, 12).padding(.vertical, 7).paperCard()
                    }
                    .buttonStyle(.plain)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(p.legs) { leg in
                            LegCard(leg: leg, times: times, defaultMode: travel, now: now, focused: leg.id == (focusedLeg ?? p.legs.first?.id), conditions: conditions,
                                    onFocus: {
                                        focusedLeg = leg.id
                                        times.prefetch(TravelMode.allCases.map { (leg.from.coordinate, leg.to.coordinate, $0) }, departure: leg.departAfter)
                                        frame([leg.from.coordinate, leg.to.coordinate])
                                    },
                                    onFindStop: { startGap(leg) },
                                    onCompass: { pointTheWay(MapThing(id: leg.to.id, kind: .stop, name: leg.to.name, subtitle: leg.to.subtitle, coordinate: leg.to.coordinate, symbol: "calendar", tint: theme.accentColor)) },
                                    onError: { message = $0 })
                                .containerRelativeFrame(.horizontal) { w, _ in p.legs.count == 1 ? w : min(w - 32, 560) }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .padding(.horizontal, -16)
                // A sideways scroll view would otherwise take all the height it's offered and cover the map.
                .fixedSize(horizontal: false, vertical: true)
                if !errandStops.isEmpty {
                    ErrandStrip(stops: errandStops) { selectedId = $0.id; focus($0.coordinate) }
                }
            }
        }
    }

    private var exploreHint: some View {
        Group {
            if lime.on && (lime.loading || (lime.loaded && lime.nearby.isEmpty)) && results.isEmpty {
                HStack(spacing: 8) {
                    if lime.loading { ProgressView().controlSize(.small) }
                    Text(lime.loading ? "Finding Limes near here…" : "No Limes within about half a mile of here.")
                }
                .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
                .padding(12).frame(maxWidth: .infinity).paperCard()
            } else if results.isEmpty {
                Text(category == nil ? "Pick a kind of place, or search. Hold anywhere on the map to save a spot." : "Nothing found here. Try moving the map.")
                    .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
                    .padding(12).frame(maxWidth: .infinity).paperCard()
            } else {
                Text("\(results.count) places · nearest first").font(.system(.footnote, design: Theme.design).italic()).foregroundStyle(Color.pencil)
                    .padding(.horizontal, 12).padding(.vertical, 7).paperCard()
            }
        }
    }

    // MARK: Actions

    private func pointTheWay(_ t: MapThing) {
        #if os(iOS)
        let target = CompassGuide.Target(id: t.id, name: t.name, subtitle: t.subtitle, lat: t.coordinate.latitude, lon: t.coordinate.longitude,
                                         symbol: t.kind == .parking ? "parkingsign" : nil)
        if let e = CompassGuide.shared.start(target) { message = e } else { showCompass = true }
        #endif
    }

    private func startTeaching(_ e: EventItem) {
        teaching = e
        selectedId = nil
        gap = nil
        // Start near where the search guessed, else near you.
        if let me = store.location.last?.coordinate { focus(me) }
    }

    /// Saves the spot under the crosshair as the building in the event's location, so every room there lands right.
    private func teach(_ e: EventItem) async {
        // Exactly where the crosshair is drawn (the map's centre sits behind the cards, a little lower).
        guard let center = crossPoint.flatMap({ pointToCoordinate?($0) }) ?? visible?.center else { return message = "Move the map a little first." }
        let loc = e.location ?? e.title
        guard !PlaceResolver.keys(loc).isEmpty else { return message = "“\(loc)” is too general to remember. Search for the place instead." }
        let key = PlaceResolver.buildingKey(loc)
        let label = key.isEmpty ? loc : key.split(separator: " ").map { $0.count <= 4 ? $0.uppercased() : $0.capitalized }.joined(separator: " ")
        var body: [String: Any] = ["label": String(label.prefix(60)), "lat": center.latitude, "lon": center.longitude,
                                   "symbol": "building.2.fill", "aliases": Array(PlaceResolver.keys(loc).map { String($0.prefix(60)) }.prefix(2))]
        if key != loc.lowercased() { body["note"] = "Taught from “\(loc)”" }
        if let err = await store.saveMapPlace(body) { message = err; return }
        teaching = nil
        store.show("Got it: \(label) is here")
    }

    private func startGap(_ leg: DayLeg) {
        let g = GapState(legId: leg.id, stay: NearbyCategory.coffee.stayMinutes, category: .coffee)
        gap = g
        selectedId = nil
        frame([leg.from.coordinate, leg.to.coordinate], padding: 2.2)
        runGapSearch(leg)
    }

    /// One search at a time: a newer choice (kind of place, how long you'll stay) cancels the older one.
    private func runGapSearch(_ leg: DayLeg) {
        gapSearch?.cancel()
        gap?.searching = true
        gap?.noTime = false
        gapSearch = Task { await findGapStops(leg) }
    }

    private func focus(_ c: CLLocationCoordinate2D) {
        withAnimation { camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: 900, longitudinalMeters: 900)) }
    }

    private func frame(_ coords: [CLLocationCoordinate2D], padding: Double = 1.6) {
        guard let first = coords.first else { return }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for c in coords { minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude); minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude) }
        // The cards cover the lower part of the map, so frame the points in the upper part.
        let latSpan = max((maxLat - minLat) * padding, 0.006)
        let span = MKCoordinateSpan(latitudeDelta: latSpan * 1.7, longitudeDelta: max((maxLon - minLon) * padding, 0.006))
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 - latSpan * 0.32, longitude: (minLon + maxLon) / 2)
        withAnimation { camera = .region(MKCoordinateRegion(center: center, span: span)) }
    }

    private func legKey(_ legs: [DayLeg]) -> String {
        let you = legs.first { $0.from.kind == .you }.map { String(format: "%.3f,%.3f", $0.from.coordinate.latitude, $0.from.coordinate.longitude) } ?? ""
        return legs.map(\.id).joined(separator: "|") + travel.rawValue + you
    }

    /// Real times for every leg in your usual mode (and walking, for the free-time maths).
    private func prefetch(_ legs: [DayLeg]) {
        var trips: [(CLLocationCoordinate2D, CLLocationCoordinate2D, TravelMode)] = []
        for leg in legs.prefix(6) {
            trips.append((leg.from.coordinate, leg.to.coordinate, travel))
            if travel != .walk { trips.append((leg.from.coordinate, leg.to.coordinate, .walk)) }
        }
        times.prefetch(trips)
    }

    // MARK: Searching

    private var searchRegion: MKCoordinateRegion? {
        if let v = visible, v.span.latitudeDelta < 1 { return v }
        return store.location.last.map { MKCoordinateRegion(center: $0.coordinate, latitudinalMeters: 4000, longitudinalMeters: 4000) }
    }

    private func search(category c: NearbyCategory) async {
        let req = MKLocalPointsOfInterestRequest(coordinateRegion: searchRegion ?? MKCoordinateRegion(.world))
        req.pointOfInterestFilter = MKPointOfInterestFilter(including: c.categories)
        searching = true
        defer { searching = false }
        do {
            results = things(try await MKLocalSearch(request: req).start().mapItems, symbol: c.symbol)
            if !results.isEmpty { frame(results.map(\.coordinate), padding: 1.3) }
        } catch {
            // Points-of-interest search can come back empty in sparse areas; fall back to a text search.
            await search(text: c.label)
        }
    }

    private func search(text: String) async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        req.resultTypes = [.pointOfInterest, .address]
        if let r = searchRegion { req.region = r }
        searching = true
        defer { searching = false }
        results = things((try? await MKLocalSearch(request: req).start().mapItems) ?? [], symbol: category?.symbol ?? "mappin")
        if !results.isEmpty { frame(results.map(\.coordinate), padding: 1.3) }
    }

    private func things(_ items: [MKMapItem], symbol: String) -> [MapThing] {
        let me = store.location.last
        func dist(_ m: MKMapItem) -> Double {
            me.map { $0.distance(from: CLLocation(latitude: m.placemark.coordinate.latitude, longitude: m.placemark.coordinate.longitude)) } ?? 0
        }
        return items.sorted { dist($0) < dist($1) }.prefix(25).enumerated().map { i, m in
            MapThing(id: "r-\(i)-\(m.name ?? "")", kind: .result, name: m.name ?? "Place", subtitle: m.placemark.title,
                     coordinate: m.placemark.coordinate, symbol: symbol, tint: .orange, item: m)
        }
    }

    /// Places of the chosen kind inside the zone where a stop still gets you there on time.
    private func findGapStops(_ leg: DayLeg) async {
        guard let g = gap else { return }
        guard let zone = zone(for: leg, g) else {
            gap?.found = []
            gap?.noTime = true
            gap?.searching = false
            return
        }
        let lats = zone.map(\.latitude), lons = zone.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        let region = MKCoordinateRegion(center: center, span: .init(latitudeDelta: lats.max()! - lats.min()!, longitudeDelta: lons.max()! - lons.min()!))
        let req = MKLocalPointsOfInterestRequest(coordinateRegion: region)
        req.pointOfInterestFilter = MKPointOfInterestFilter(including: g.category.categories)
        var items = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
        if items.isEmpty {
            let text = MKLocalSearch.Request()
            text.naturalLanguageQuery = g.category.label
            text.region = region
            items = (try? await MKLocalSearch(request: text).start().mapItems) ?? []
        }
        guard !Task.isCancelled, let current = gap, current.legId == g.legId, current.category == g.category, current.stay == g.stay else { return }
        let arrive = leg.arriveBy ?? now
        let budget = arrive.timeIntervalSince(max(now, leg.departAfter)) - 3 * 60
        let stay = Double(current.stay) * 60
        let fits = items.map { m -> (MKMapItem, TimeInterval) in
            (m, StopZone.spare(from: leg.from.coordinate, via: m.placemark.coordinate, to: leg.to.coordinate, budget: budget, stay: stay, times: times))
        }
        .filter { $0.1 >= 0 }
        .sorted { $0.1 > $1.1 }
        .prefix(8)
        var found: [MapThing] = []
        for (i, pair) in fits.enumerated() {
            let (m, spare) = pair
            found.append(MapThing(id: "g-\(i)-\(m.name ?? "")", kind: .result, name: m.name ?? current.category.label,
                                  subtitle: "\(TravelTimes.text(spare)) to spare · \(m.placemark.title ?? "")",
                                  coordinate: m.placemark.coordinate, symbol: current.category.symbol, tint: theme.accentColor, item: m))
        }
        // Real walking times for the best few, so "to spare" firms up.
        times.prefetch(fits.prefix(5).flatMap { [(leg.from.coordinate, $0.0.placemark.coordinate, .walk), ($0.0.placemark.coordinate, leg.to.coordinate, .walk)] })
        gap?.found = found
        gap?.searching = false
    }

    // MARK: Errands on the way

    private func errandKey(_ legs: [DayLeg]) -> String {
        let todos = store.todos.filter { !$0.done }.compactMap { t in ErrandKind.match(t.title).map { "\(t.id):\($0.label)" } }
        let anchor = store.location.last.map { String(format: "%.2f,%.2f", $0.coordinate.latitude, $0.coordinate.longitude) } ?? ""
        return todos.joined(separator: ",") + "|" + (legs.first?.id ?? "") + "|" + anchor
    }

    /// For each to-do that needs a place, the nearby one that adds the least to your next trip.
    private func findErrandStops(_ legs: [DayLeg]) async {
        let errands = store.todos.filter { !$0.done && !$0.isSnoozed() }.compactMap { t in ErrandKind.match(t.title).map { Errand(todo: t, kind: $0) } }
        var seen = Set<String>()
        let unique = errands.filter { seen.insert($0.kind.label).inserted }.prefix(4)
        guard !unique.isEmpty else { errandStops = []; return }
        let from = legs.first?.from.coordinate ?? store.location.last?.coordinate
        let to = legs.first?.to.coordinate ?? store.settings.flatMap { $0.home }.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } ?? from
        guard let from, let to else { errandStops = []; return }
        let mid = CLLocationCoordinate2D(latitude: (from.latitude + to.latitude) / 2, longitude: (from.longitude + to.longitude) / 2)
        let span = max(abs(from.latitude - to.latitude), abs(from.longitude - to.longitude)) * 1.6 + 0.02
        let region = MKCoordinateRegion(center: mid, span: .init(latitudeDelta: span, longitudeDelta: span))
        let direct = TravelTimes.estimate(from, to, .walk).seconds
        var out: [ErrandStop] = []
        for e in unique {
            let items: [MKMapItem]
            if !e.kind.categories.isEmpty {
                let req = MKLocalPointsOfInterestRequest(coordinateRegion: region)
                req.pointOfInterestFilter = MKPointOfInterestFilter(including: e.kind.categories)
                items = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
            } else {
                let req = MKLocalSearch.Request()
                req.naturalLanguageQuery = e.kind.query
                req.region = region
                items = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
            }
            let best = items.map { m in
                (m, TravelTimes.estimate(from, m.placemark.coordinate, .walk).seconds + TravelTimes.estimate(m.placemark.coordinate, to, .walk).seconds - direct)
            }.min { $0.1 < $1.1 }
            guard let (m, detour) = best else { continue }
            out.append(ErrandStop(errand: e, thing: MapThing(id: "e-\(e.id)", kind: .errand, name: m.name ?? e.kind.label,
                                                             subtitle: "For “\(e.todo.title)”", coordinate: m.placemark.coordinate,
                                                             symbol: e.kind.symbol, tint: theme.accentColor, item: m),
                                  detour: max(0, detour)))
        }
        errandStops = out
    }
}

// MARK: - Small pieces

private struct Chip: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    let symbol: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(label, systemImage: symbol).font(.system(.subheadline, design: Theme.design).weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? theme.accentColor : Color.cardBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? Color.clear : Color.rule, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}

private struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(Color.cardBackground, in: Circle())
                .overlay(Circle().strokeBorder(Color.rule, lineWidth: 0.75))
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A numbered stop on today's route, like a margin note.
private struct NumberTag: View {
    let number: Int
    let tint: Color
    let selected: Bool
    var body: some View {
        Text("\(number)")
            .font(.system(size: 15, weight: .bold, design: Theme.design))
            .foregroundStyle(.white)
            .frame(width: selected ? 34 : 28, height: selected ? 34 : 28)
            .background(tint, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }
}

/// A pin from Instinct: a small paper tag with a serif label.
private struct PaperTag: View {
    let text: String
    let symbol: String
    let tint: Color
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: Platform.symbolName(symbol)).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(text).font(.system(size: 12, weight: .semibold, design: Theme.design)).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: 170)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(tint.opacity(0.6), lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
    }
}

/// "14 min · arrive 9:52 · 8 min early" for one way of getting there.
private struct ModeRow: View {
    @Environment(ThemeStore.self) private var theme
    let mode: TravelMode
    let trip: TravelTimes.Trip
    let leg: DayLeg?
    let selected: Bool
    let now: Date
    var best = false
    var tag: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: Self.symbol(mode)).frame(width: 22).foregroundStyle(selected ? theme.accentColor : Color.pencil)
                Text(mode.shortLabel).font(.system(.subheadline, design: Theme.design).weight(selected ? .semibold : .regular))
                if best {
                    Text("Best").font(.system(size: 10, weight: .bold, design: Theme.design)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(theme.accentColor, in: Capsule())
                }
                if let tag { Text(tag).font(.caption2).foregroundStyle(Color.pencil).lineLimit(1) }
                Spacer(minLength: 6)
                Text((trip.real ? "" : "~") + TravelTimes.text(trip.seconds)).font(.system(.subheadline, design: Theme.design).monospacedDigit())
                if let leg { verdict(leg) }
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .background(selected ? theme.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func verdict(_ leg: DayLeg) -> some View {
        switch leg.verdict(trip.seconds) {
        case .late: Text("late \(TravelTimes.text(-(leg.spare(trip.seconds) ?? 0)))").font(.caption.weight(.semibold)).foregroundStyle(.red)
        case .tight: Text("tight").font(.caption.weight(.semibold)).foregroundStyle(.orange)
        case .plenty: Text("+\(TravelTimes.text(leg.spare(trip.seconds) ?? 0))").font(.caption).foregroundStyle(.green)
        case .open: Text("arrive \(Fmt.time(max(now, leg.departAfter).addingTimeInterval(trip.seconds)))").font(.caption).foregroundStyle(Color.pencil)
        case .overlap: Text("overlaps").font(.caption.weight(.semibold)).foregroundStyle(.orange)
        }
    }

    /// The way worth taking: quick enough to be on time, but cheap and easy too. Raw speed alone would
    /// pick driving for every trip, so each mode carries a cost in minutes (fare, parking, finding a
    /// scooter), and rain counts against walking and scooters.
    static func best(_ trips: [TravelMode: TravelTimes.Trip], leg: DayLeg?, conditions: Conditions?, depart: Date, limeNearby: Bool = false) -> TravelMode? {
        func cost(_ m: TravelMode) -> TimeInterval {
            let t = trips[m]?.seconds ?? .infinity
            let wet = (m == .walk || m == .scooter) && (conditions?.rains(between: depart, and: depart.addingTimeInterval(t)) ?? false)
            let overhead: TimeInterval = switch m {
            case .walk: 0
            case .transit: 3 * 60
            // A fare, and a walk to find one unless one is known to be close.
            case .scooter: limeNearby ? 5 * 60 : 9 * 60
            case .drive: 9 * 60
            }
            return t + overhead + (wet ? 10 * 60 : 0)
        }
        let modes = trips.keys.sorted { cost($0) < cost($1) }
        guard let leg, leg.arriveBy != nil else { return modes.first }
        // When nothing gets you there on time, the best is the one that's least late.
        return modes.first { (leg.spare(trips[$0]!.seconds) ?? 0) >= 0 }
            ?? trips.min { $0.value.seconds < $1.value.seconds }?.key
    }

    /// One short reason to think twice about a mode: rain, CTA alerts, how far the nearest Lime is.
    static func tag(_ m: TravelMode, trip: TravelTimes.Trip, conditions: Conditions?, depart: Date, lime: LimeLayer?, from: CLLocationCoordinate2D? = nil) -> String? {
        switch m {
        case .walk:
            return conditions?.rains(between: depart, and: depart.addingTimeInterval(trip.seconds)) == true ? "rain" : nil
        case .scooter:
            if conditions?.rains(between: depart, and: depart.addingTimeInterval(trip.seconds)) == true { return "rain" }
            return lime?.nearestText(from: from)
        case .transit:
            guard let n = conditions?.transitAlerts.count, n > 0 else { return nil }
            return n == 1 ? "CTA alert" : "\(n) CTA alerts"
        case .drive:
            return nil
        }
    }

    static func symbol(_ m: TravelMode) -> String {
        switch m {
        case .walk: "figure.walk"
        case .transit: "tram.fill"
        case .scooter: "scooter"
        case .drive: "car.fill"
        }
    }
}

// MARK: - A leg of today's route

private struct LegCard: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let leg: DayLeg
    let times: TravelTimes
    /// Your usual way of getting around (Settings). Picking another row in Compare changes only this card.
    let defaultMode: TravelMode
    let now: Date
    let focused: Bool
    let conditions: Conditions?
    let onFocus: () -> Void
    let onFindStop: () -> Void
    let onCompass: () -> Void
    let onError: (String) -> Void
    @State private var expanded = false
    @State private var picked: TravelMode?
    private var travel: TravelMode { picked ?? defaultMode }

    /// Stops along the way are planned on foot, so free time is counted on foot too.
    private var walkTime: TimeInterval { times.trip(leg.from.coordinate, leg.to.coordinate, .walk).seconds }

    var body: some View {
        let mine = times.trip(leg.from.coordinate, leg.to.coordinate, travel)
        let verdict = leg.verdict(mine.seconds)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(header).font(.system(size: 10, weight: .semibold, design: Theme.design)).tracking(0.8)
                        .foregroundStyle(verdict == .late ? .red : verdict == .tight || verdict == .overlap ? .orange : theme.accentColor).lineLimit(1)
                    Text(leg.to.name).font(.system(.headline, design: Theme.design)).lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Text((mine.real ? "" : "~") + TravelTimes.text(mine.seconds)).font(.system(.headline, design: Theme.design).monospacedDigit())
                    Text(travel.shortLabel.lowercased()).font(.caption).foregroundStyle(Color.pencil)
                }
            }
            Text(summary(mine.seconds, verdict)).font(.system(.subheadline, design: Theme.design))
                .foregroundStyle(verdict == .late ? Color.red : Color.primary).lineLimit(2)
            if expanded {
                let trips = Dictionary(uniqueKeysWithValues: TravelMode.allCases.map { ($0, times.trip(leg.from.coordinate, leg.to.coordinate, $0)) })
                let depart = max(now, leg.departAfter)
                let best = ModeRow.best(trips, leg: leg, conditions: conditions, depart: depart)
                VStack(spacing: 2) {
                    ForEach(TravelMode.allCases) { m in
                        ModeRow(mode: m, trip: trips[m]!, leg: leg, selected: m == travel, now: now, best: m == best,
                                tag: ModeRow.tag(m, trip: trips[m]!, conditions: conditions, depart: depart, lime: nil)) {
                            picked = m
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Button { leg.to.destinationOpen(travel) } label: { Label("Go", systemImage: "arrow.triangle.turn.up.right.diamond.fill").lineLimit(1).fixedSize() }
                    .buttonStyle(.borderedProminent).tint(theme.accentColor)
                Button { withAnimation(.snappy) { expanded.toggle() }; onFocus() } label: { ViewThatFits(in: .horizontal) { Label(expanded ? "Less" : "Compare", systemImage: "list.bullet").lineLimit(1).fixedSize(); Image(systemName: "list.bullet") } }
                    .accessibilityLabel(expanded ? "Less" : "Compare")
                    .buttonStyle(.bordered)
                Menu {
                    #if os(iOS)
                    Button { onCompass() } label: { Label("Point the way", systemImage: "location.north.line.fill") }
                    if let leave = leg.leaveAt(mine.seconds), leave > now {
                        Button { startCountdown(leave) } label: { Label("Leave-by countdown", systemImage: "timer") }
                    }
                    if travel == .scooter { Button { Lime.open() } label: { Label("Open Lime", systemImage: "scooter") } }
                    #endif
                    if leg.freeTime(walkTime) != nil { Button { onFindStop() } label: { Label("Find a stop on the way", systemImage: "cup.and.saucer") } }
                    if let arrive = leg.arriveBy, leg.to.kind == .event, verdict == .late {
                        Button { Task { await tellLate(arrive, mine.seconds) } } label: { Label("Tell my agent I'm running late", systemImage: "clock.badge.exclamationmark") }
                    }
                    Button { leg.to.destinationOpen(travel) } label: { Label("Open in Maps", systemImage: "map") }
                    Button { RideHandoff.openUber(to: leg.to.coordinate, name: leg.to.name, address: leg.to.event?.location) } label: { Label("Order an Uber myself", systemImage: "car.fill") }
                } label: { Image(systemName: "ellipsis").frame(width: 30, height: 22) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("More")
                Spacer(minLength: 0)
                if let free = leg.freeTime(walkTime) {
                    Button(action: onFindStop) { Text("\(TravelTimes.text(free)) free").font(.system(.caption, design: Theme.design).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8) }
                        .buttonStyle(.bordered).tint(theme.accentColor)
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .paperCard()
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? theme.accentColor.opacity(0.5) : .clear, lineWidth: 1.2))
        .contentShape(Rectangle())
        .onTapGesture(perform: onFocus)
    }

    private var header: String {
        let from = leg.from.kind == .you ? "NOW" : leg.from.number.map { "STOP \($0)" } ?? leg.from.name.uppercased()
        let to = leg.to.number.map { "STOP \($0)" } ?? leg.to.name.uppercased()
        let at = leg.arriveBy.map { " · \(Fmt.time($0))" } ?? ""
        return "\(from) → \(to)\(at)"
    }

    private func summary(_ travel: TimeInterval, _ v: DayLeg.Verdict) -> String {
        switch v {
        case .open:
            return "Leave whenever · home around \(Fmt.time(leg.departAfter.addingTimeInterval(travel)))"
        case .late:
            return "You'll be about \(TravelTimes.text(-(leg.spare(travel) ?? 0))) late. Try a faster way, or tell your agent."
        case .overlap:
            return "\(leg.to.name) starts before \(leg.from.name) ends. Leave early to make it."
        case .tight, .plenty:
            guard let leave = leg.leaveAt(travel) else { return "" }
            if leave <= now { return "Leave now · \(TravelTimes.text(leg.spare(travel) ?? 0)) to spare" }
            return "Leave by \(Fmt.time(leave)) · in \(TravelTimes.text(leave.timeIntervalSince(now)))"
        }
    }

    private func tellLate(_ arrive: Date, _ travel: TimeInterval) async {
        let eta = max(now, leg.departAfter).addingTimeInterval(travel)
        let late = Int((eta.timeIntervalSince(arrive) / 60).rounded())
        guard late >= 1 else { return }
        let how = switch self.travel {
        case .walk: "on foot"
        case .transit: "by CTA"
        case .scooter: "by scooter"
        case .drive: "by car"
        }
        let note = "Running about \(late) min late to \(leg.to.name) (starts \(Fmt.time(arrive))). ETA \(Fmt.time(eta)) \(how)."
        if let e = await store.runningLate(note: note) { onError(e) }
    }

    #if os(iOS)
    private func startCountdown(_ leave: Date) {
        let item = ScheduleItem(title: leg.to.name, start: leg.arriveBy, end: nil, allDay: false, location: leg.to.event?.location,
                                leaveBy: leave, category: leg.to.event?.category)
        store.startActivity { try LiveActivities.startLeave(item) }
    }
    #endif
}

private extension DayStop {
    @MainActor func destinationOpen(_ mode: TravelMode) {
        Destination(name: name, coordinate: coordinate, address: event?.location).open(mode)
    }
}

// MARK: - "Fits before…": find a stop on the way

private struct GapCard: View {
    @Environment(ThemeStore.self) private var theme
    let leg: DayLeg
    @Binding var state: MapScreen.GapState
    let now: Date
    let onPick: (MapThing) -> Void
    let onClose: () -> Void
    let refresh: () -> Void

    var body: some View {
        let budget = (leg.arriveBy ?? now).timeIntervalSince(max(now, leg.departAfter))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("FITS BEFORE \(leg.to.name.uppercased())").font(.system(size: 10, weight: .semibold, design: Theme.design)).tracking(0.8)
                        .foregroundStyle(theme.accentColor).lineLimit(1)
                    Text("\(TravelTimes.text(budget)) to get there").font(.system(.headline, design: Theme.design))
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Color.pencil) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([NearbyCategory.coffee, .food, .study, .groceries, .pharmacy, .atm]) { c in
                        Chip(label: c.label, symbol: c.symbol, on: state.category == c) {
                            state.category = c
                            state.stay = max(5, c.stayMinutes)
                            refresh()
                        }
                    }
                }
            }
            Stepper("Stay about \(state.stay) min", value: $state.stay, in: 5...90, step: 5)
                .font(.system(.subheadline, design: Theme.design))
                .onChange(of: state.stay) { refresh() }
            if state.searching {
                ProgressView().frame(maxWidth: .infinity)
            } else if state.noTime {
                Text("No time for a stop before \(leg.to.name) now. Head straight there.")
                    .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
            } else if state.found.isEmpty {
                Text("No \(state.category.label.lowercased()) you can reach and still be on time with a \(state.stay)-minute stay. Try a shorter stay or another kind of place.")
                    .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
            } else {
                ForEach(state.found.prefix(4)) { t in
                    Button { onPick(t) } label: {
                        HStack {
                            Image(systemName: t.symbol).foregroundStyle(theme.accentColor).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).font(.system(.subheadline, design: Theme.design).weight(.semibold)).lineLimit(1)
                                Text(t.subtitle ?? "").font(.caption).foregroundStyle(Color.pencil).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.pencil)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .paperCard()
    }
}

// MARK: - Errands on the way

private struct ErrandStrip: View {
    @Environment(ThemeStore.self) private var theme
    let stops: [MapScreen.ErrandStop]
    let pick: (MapThing) -> Void
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ERRANDS ON THE WAY").font(.system(size: 10, weight: .semibold, design: Theme.design)).tracking(0.8).foregroundStyle(theme.accentColor)
                Spacer()
            }
            ForEach(stops.prefix(expanded ? stops.count : 1)) { s in
                Button { pick(s.thing) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: s.errand.kind.symbol).foregroundStyle(theme.accentColor).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.errand.todo.title).font(.system(.subheadline, design: Theme.design)).lineLimit(1)
                            Text("\(s.thing.name) · \(s.detour < 90 ? "right on the way" : "+\(TravelTimes.text(s.detour)) walk")")
                                .font(.caption).foregroundStyle(Color.pencil).lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if stops.count > 1 {
                Button(expanded ? "Show fewer" : "\(stops.count - 1) more") { withAnimation(.snappy) { expanded.toggle() } }
                    .font(.system(.caption, design: Theme.design)).buttonStyle(.plain).foregroundStyle(theme.accentColor)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }
}

private struct EmptyDayCard: View {
    let errands: [MapScreen.ErrandStop]
    let hasHome: Bool
    let denied: Bool
    let hasEvents: Bool
    let pick: (MapThing) -> Void
    var body: some View {
        VStack(spacing: 8) {
            if errands.isEmpty {
                VStack(spacing: 4) {
                    Text(hasEvents ? "Nothing left today with a place to get to." : "Nothing on today's schedule.")
                    if denied { Text("Turn on location for Fyrvakt in Settings to plan trips from where you are.").font(.footnote) }
                    else if !hasHome { Text("Set Home in Settings so the plan includes the trip back.").font(.footnote) }
                }
                .font(.system(.subheadline, design: Theme.design)).foregroundStyle(Color.pencil).multilineTextAlignment(.center)
                .padding(12).frame(maxWidth: .infinity).paperCard()
            } else {
                ErrandStrip(stops: errands, pick: pick)
            }
        }
    }
}

// MARK: - Saved places, parking and pins from Instinct

private struct SavedList: View {
    @Environment(AppStore.self) private var store
    let things: [MapThing]
    let pick: (MapThing) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if things.isEmpty {
                Text("Save places you go often (hold anywhere on the map, or tap ★). Your agent can see them, and it can pin places for you too.")
                    .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(things) { t in
                            Button { pick(t) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: Platform.symbolName(t.symbol)).foregroundStyle(t.tint).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(t.name).font(.system(.subheadline, design: Theme.design).weight(.semibold)).lineLimit(1)
                                        if let s = t.note ?? t.subtitle { Text(s).font(.caption).foregroundStyle(Color.pencil).lineLimit(1) }
                                    }
                                    Spacer()
                                    if let d = Distance.fromYou(t.coordinate, store.location.last) {
                                        Text(d.components(separatedBy: " · ").first ?? d).font(.caption.monospacedDigit()).foregroundStyle(Color.pencil)
                                    }
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }
}

// MARK: - Card for whatever you tapped

private struct ThingCard: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    let thing: MapThing
    let times: TravelTimes
    let defaultMode: TravelMode
    let conditions: Conditions?
    let lime: LimeLayer
    let onClose: () -> Void
    let onCompass: (MapThing) -> Void
    let onError: (String) -> Void
    @State private var saving = false
    @State private var confirmRide = false
    @State private var confirmRemove = false
    @State private var picked: TravelMode?
    private var travel: TravelMode { picked ?? defaultMode }
    @State private var lookAround: MKLookAroundScene?
    @State private var showLook = false

    var body: some View {
        let me = store.location.last.map { DayPlan.rounded($0.coordinate) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    if let k = kicker { Text(k).font(.system(size: 10, weight: .semibold, design: Theme.design)).tracking(0.8).foregroundStyle(thing.tint) }
                    Text(thing.name).font(.system(.headline, design: Theme.design))
                    if let s = thing.subtitle, !s.isEmpty { Text(s).font(.caption).foregroundStyle(Color.pencil).lineLimit(2) }
                    if let n = thing.note, !n.isEmpty { Text(n).font(.system(.footnote, design: Theme.design).italic()).lineLimit(3) }
                    if let ev = thing.event, let leave = ev.leaveBy, leave > .now {
                        Label("Leave by \(Fmt.time(leave))", systemImage: "figure.walk").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Color.pencil) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
            if let me {
                let trips = Dictionary(uniqueKeysWithValues: TravelMode.allCases.map { ($0, times.trip(me, thing.coordinate, $0)) })
                let best = ModeRow.best(trips, leg: nil, conditions: conditions, depart: .now, limeNearby: (lime.nearestMeters(from: me) ?? .infinity) < 400)
                VStack(spacing: 2) {
                    ForEach(TravelMode.allCases) { m in
                        ModeRow(mode: m, trip: trips[m]!, leg: nil, selected: m == travel, now: .now, best: m == best,
                                tag: ModeRow.tag(m, trip: trips[m]!, conditions: conditions, depart: .now, lime: lime, from: me)) {
                            picked = m
                        }
                    }
                }
            }
            if showLook, let scene = lookAround {
                LookAroundPreview(initialScene: scene)
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 8) {
                Button { thing.destination.open(travel) } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(theme.accentColor)
                #if os(iOS)
                Button { onCompass(thing) } label: { Image(systemName: "location.north.line.fill") }
                    .buttonStyle(.bordered).accessibilityLabel("Point the way")
                if travel == .scooter {
                    Button { Lime.open() } label: { Image(systemName: "scooter") }.buttonStyle(.bordered).tint(.green).accessibilityLabel("Open Lime")
                }
                #endif
                Menu {
                    if thing.kind != .home {
                        Button { confirmRide = true } label: { Label("Ask your agent for a ride here", systemImage: "car.fill") }
                        Button { RideHandoff.openUber(to: thing.coordinate, name: thing.name, address: thing.place?.address ?? thing.item?.placemark.title) } label: { Label("Order an Uber myself", systemImage: "car.2.fill") }
                    }
                    if lookAround != nil {
                        Button { withAnimation(.snappy) { showLook.toggle() } } label: { Label(showLook ? "Hide street view" : "Look around", systemImage: "binoculars") }
                    }
                    if let p = thing.place, p.fromAgent {
                        Button { Task { await store.keepMapPlace(p) } } label: { Label("Keep as my place", systemImage: "star") }
                    }
                } label: { Image(systemName: "ellipsis").frame(height: 20) }
                    .accessibilityLabel("More")
                    .buttonStyle(.bordered)
                if [.result, .stop, .errand].contains(thing.kind) {
                    Button { Task { await save() } } label: { Image(systemName: saving ? "star.fill" : "star") }
                        .buttonStyle(.bordered).disabled(saving).accessibilityLabel("Save this place")
                }
                if let p = thing.place {
                    Button(role: .destructive) { confirmRemove = true } label: { Image(systemName: "trash") }
                        .buttonStyle(.bordered).accessibilityLabel(p.isParking ? "Forget where I parked" : "Remove")
                }
                if let phone = thing.item?.phoneNumber, let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                    Link(destination: url) { Image(systemName: "phone.fill") }.buttonStyle(.bordered).accessibilityLabel("Call \(thing.name)")
                }
                if let url = thing.item?.url ?? thing.place?.url {
                    Link(destination: url) { Image(systemName: "safari") }.buttonStyle(.bordered).accessibilityLabel("Website")
                }
            }
        }
        .padding(16)
        .paperCard()
        .task(id: thing.id + (me.map { String(format: "%.3f,%.3f", $0.latitude, $0.longitude) } ?? "")) {
            showLook = false
            lookAround = nil
            if let me { times.prefetch(TravelMode.allCases.map { (me, thing.coordinate, $0) }) }
            if travel == .scooter { await lime.load() }
            lookAround = try? await MKLookAroundSceneRequest(coordinate: thing.coordinate).scene
        }
        .confirmationDialog(thing.place?.isParking == true ? "Forget where you parked?" : "Remove \(thing.name) from your map?",
                            isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(thing.place?.isParking == true ? "Forget it" : "Remove", role: .destructive) {
                if let p = thing.place { Task { await store.deleteMapPlace(p); onClose() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if thing.place?.fromAgent == true { Text("Your agent won't pin it again unless something new comes up.") }
        }
        .confirmationDialog("Ask your agent for a ride to \(thing.name)?", isPresented: $confirmRide, titleVisibility: .visible) {
            Button("Ask for a ride") {
                Task { if let e = await store.rideTo(label: thing.name, coordinate: thing.coordinate, address: thing.place?.address ?? thing.item?.placemark.title) { onError(e) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Prefs.shareRideLocation ? "Your agent gets your current location as the pickup spot." : "Your location isn't shared (see Settings).")
        }
    }

    private var kicker: String? {
        switch thing.kind {
        case .stop: thing.number.map { "STOP \($0) TODAY" }
        case .parking: "WHERE YOU PARKED"
        case .agent: "PINNED BY YOUR AGENT"
        case .saved: "SAVED PLACE"
        case .errand: "ERRAND STOP"
        case .home: "HOME"
        case .result: nil
        }
    }

    private func save() async {
        saving = true
        var body: [String: Any] = ["label": String(thing.name.prefix(60)), "lat": thing.coordinate.latitude, "lon": thing.coordinate.longitude]
        if let a = thing.item?.placemark.title ?? thing.event?.location { body["address"] = String(a.prefix(200)) }
        if let e = await store.saveMapPlace(body) { onError(e); saving = false } else { store.show("Saved “\(thing.name)”") }
    }
}

// MARK: - Saving a spot (or where you parked)

private struct SaveSpotSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @State var spot: MapScreen.NewSpot
    @State private var note = ""
    @State private var symbol = "star.fill"
    @State private var meter = 0
    @State private var error: String?
    @State private var busy = false

    /// "books.vertical.fill" → "Books vertical", for VoiceOver.
    private static func symbolName(_ s: String) -> String {
        let words = s.split(separator: ".").filter { $0 != "fill" && $0 != "circle" }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static let symbols = ["star.fill", "books.vertical.fill", "cup.and.saucer.fill", "fork.knife", "dumbbell.fill", "building.2.fill",
                                  "door.left.hand.open", "bicycle", "person.2.fill", "heart.fill", "briefcase.fill", "music.note"]

    var body: some View {
        NavigationStack {
            FyrForm {
                Section {
                    Map(initialPosition: .region(MKCoordinateRegion(center: spot.coordinate, latitudinalMeters: 300, longitudinalMeters: 300)), interactionModes: []) {
                        Marker(spot.label.isEmpty ? "Here" : spot.label, systemImage: spot.parking ? "parkingsign" : symbol, coordinate: spot.coordinate)
                            .tint(spot.parking ? .blue : theme.accentColor)
                    }
                    .frame(height: 150)
                    .listRowInsets(EdgeInsets())
                }
                if spot.parking {
                    Section {
                        TextField("Note (e.g. Level 3, near the stairs)", text: $note)
                        #if os(iOS)
                        Picker("Meter", selection: $meter) {
                            Text("No meter").tag(0)
                            ForEach([15, 30, 60, 90, 120, 180], id: \.self) { m in Text(TravelTimes.text(Double(m) * 60)).tag(m) }
                        }
                        #endif
                    } footer: {
                        #if os(iOS)
                        Text(meter > 0 ? "A countdown goes on your Lock Screen. Tap the P on the map, then Point the way, to walk back." : "Tap the P on the map later, then Point the way, to walk back.")
                        #else
                        Text("It's forgotten after two days.")
                        #endif
                    }
                } else {
                    Section("Name") {
                        TextField("e.g. Quiet floor, Library", text: $spot.label)
                        TextField("Note (entrance, room, anything)", text: $note)
                    }
                    Section("Icon") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                            ForEach(Self.symbols, id: \.self) { s in
                                Button { symbol = s } label: {
                                    Image(systemName: s).frame(maxWidth: .infinity).frame(height: 34)
                                        .foregroundStyle(symbol == s ? Color.white : Color.primary)
                                        .background(symbol == s ? theme.accentColor : Color.fieldBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Self.symbolName(s))
                                .accessibilityAddTraits(symbol == s ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
            }
            .groupedForm()
            .navigationTitle(spot.parking ? "Where you parked" : "Save this spot")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Saving…" : "Save") { Task { await save() } }
                        .disabled(busy || (!spot.parking && spot.label.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
        .notebookType()
    }

    private func save() async {
        busy = true
        var body: [String: Any] = ["lat": spot.coordinate.latitude, "lon": spot.coordinate.longitude]
        if spot.parking {
            body["kind"] = "parking"
            body["label"] = "Parked here"
            body["symbol"] = "parkingsign"
            // Forget the spot an hour after the meter runs out (or after two days with no meter).
            if meter > 0 { body["expires_at"] = Date.now.addingTimeInterval(Double(meter + 60) * 60).ISO8601Format() }
        } else {
            body["label"] = spot.label.trimmingCharacters(in: .whitespaces)
            body["symbol"] = symbol
        }
        if !note.trimmingCharacters(in: .whitespaces).isEmpty { body["note"] = note.trimmingCharacters(in: .whitespaces) }
        if let e = await store.saveMapPlace(body) {
            error = e
            busy = false
            return
        }
        #if os(iOS)
        if spot.parking, meter > 0 {
            _ = await store.startLiveActivity(["preset": "countdown", "title": "Parking meter", "symbol": "parkingsign", "color": "blue",
                                               "duration_minutes": meter, "status": "Meter's up", "key": "parking-meter"])
        }
        #endif
        store.show(spot.parking ? "Saved where you parked" : "Saved “\(spot.label)”")
        dismiss()
    }
}

// MARK: - Lime scooters (Lime's public feed for Chicago, fetched by the phone only when you ask)

@MainActor
@Observable
final class LimeLayer {
    struct Vehicle: Identifiable, Hashable {
        let id: String
        let lat: Double
        let lon: Double
        let rangeMeters: Int?
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
        static func == (a: Vehicle, b: Vehicle) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    var on = false
    private(set) var nearby: [Vehicle] = []
    /// Metres from where you asked to the closest scooter.
    private(set) var nearestMeters: Double?
    private var all: [Vehicle] = []
    private var fetchedAt: Date?
    /// True while the feed is downloading (it's a few MB, so it can take a few seconds).
    private(set) var loading = false
    /// The feed has been fetched at least once.
    var loaded: Bool { fetchedAt != nil }

    private static let feed = URL(string: "https://data.lime.bike/api/partners/v2/gbfs/chicago/free_bike_status")!

    /// "Lime 140 m away", measured from `c` (you), not from where the map is looking.
    func nearestText(from c: CLLocationCoordinate2D?) -> String? {
        guard let c, !all.isEmpty else { return nil }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        guard let m = all.lazy.map({ here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) }).min(), m < 2000 else { return nil }
        return "Lime \(Distance.text(m)) away"
    }

    /// Makes sure positions are recent (at most every 90 seconds; the feed is a few MB).
    func load() async {
        guard !loading, fetchedAt.map({ Date.now.timeIntervalSince($0) > 90 }) ?? true else { return }
        loading = true
        if let fresh = await Self.fetch() {
            all = fresh
            fetchedAt = .now
        }
        loading = false
    }

    /// Metres from `c` to the closest scooter, once the feed is loaded.
    func nearestMeters(from c: CLLocationCoordinate2D?) -> Double? {
        guard let c, !all.isEmpty else { return nil }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return all.lazy.map { here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) }.min()
    }

    /// Fresh positions, and the ones near `c` for the map's dots.
    func refresh(around c: CLLocationCoordinate2D?) async {
        guard let c else { return }
        await load()
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let close = all.map { ($0, here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon))) }
            .filter { $0.1 < 900 }
            .sorted { $0.1 < $1.1 }
        nearby = close.prefix(60).map(\.0)
        nearestMeters = close.first?.1
    }

    private nonisolated static func fetch() async -> [Vehicle]? {
        struct Feed: Decodable {
            struct Data: Decodable { let bikes: [Bike] }
            struct Bike: Decodable {
                let bike_id: String
                let lat: Double
                let lon: Double
                let is_reserved: Bool?
                let is_disabled: Bool?
                let current_range_meters: Double?
            }
            let data: Data
        }
        var req = URLRequest(url: feed)
        req.timeoutInterval = 20
        guard let (data, res) = try? await URLSession.shared.data(for: req), (res as? HTTPURLResponse)?.statusCode == 200,
              let f = try? JSONDecoder().decode(Feed.self, from: data) else { return nil }
        return f.data.bikes.filter { $0.is_reserved != true && $0.is_disabled != true }
            .map { Vehicle(id: $0.bike_id, lat: $0.lat, lon: $0.lon, rangeMeters: $0.current_range_meters.map { Int($0) }) }
    }
}

private struct LimeDot: View {
    let range: Int?
    var body: some View {
        Image(systemName: "scooter")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Color(red: 0.0, green: 0.73, blue: 0.27), in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.2))
            .opacity((range ?? 10_000) < 3000 ? 0.45 : 1)
            .accessibilityLabel("Lime scooter")
    }
}

// MARK: - Weather and CTA alerts

/// One line under the mode switch: the weather, and the worst CTA alert.
private struct ConditionsLine: View {
    let conditions: Conditions

    var body: some View {
        HStack(spacing: 10) {
            if let w = conditions.weather {
                Label {
                    Text("\(w.tempF)° \(w.summary.lowercased())\(w.rain.map { " · rain \(Fmt.time($0.from))" } ?? "")").lineLimit(1)
                } icon: { Image(systemName: w.rain != nil ? "cloud.rain" : "thermometer.medium") }
                .fixedSize()
            }
            if let a = conditions.transitAlerts.first {
                Button { if let u = a.url { Platform.open(u) } } label: {
                    Label {
                        Text("\(a.routes.first ?? "CTA"): \(a.impact.isEmpty ? a.headline : a.impact)\(conditions.transitAlerts.count > 1 ? " +\(conditions.transitAlerts.count - 1)" : "")")
                            .lineLimit(1)
                    } icon: { Image(systemName: "tram.fill").foregroundStyle(a.major ? .red : .orange) }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .font(.system(.caption, design: Theme.design))
        .foregroundStyle(Color.pencil)
    }
}

private struct ConditionsStrip: View {
    let conditions: Conditions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let w = conditions.weather {
                HStack(spacing: 6) {
                    Image(systemName: w.rain != nil ? "cloud.rain" : "thermometer.medium").foregroundStyle(Color.pencil)
                    Text(weatherLine(w)).lineLimit(1)
                }
            }
            if let a = conditions.transitAlerts.first {
                Button {
                    if let u = a.url { Platform.open(u) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "tram.fill").foregroundStyle(a.major ? .red : .orange)
                        Text("\(a.routes.first.map { "\($0): " } ?? "")\(a.impact.isEmpty ? a.headline : a.impact)").lineLimit(1)
                        if conditions.transitAlerts.count > 1 { Text("+\(conditions.transitAlerts.count - 1)").foregroundStyle(Color.pencil) }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(.footnote, design: Theme.design))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    private func weatherLine(_ w: Conditions.Weather) -> String {
        var parts = ["\(w.tempF)°", w.feelsF != w.tempF ? "feels \(w.feelsF)°" : nil, w.summary].compactMap { $0 }
        if w.windMph >= 15 { parts.append("wind \(w.windMph) mph") }
        if let r = w.rain { parts.append("rain \(Fmt.time(r.from))–\(Fmt.time(r.to))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - "Where is this?": place an event by moving the map

private struct Crosshair: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        ZStack {
            Circle().strokeBorder(theme.accentColor, lineWidth: 2).frame(width: 34, height: 34)
            Rectangle().fill(theme.accentColor).frame(width: 2, height: 46)
            Rectangle().fill(theme.accentColor).frame(width: 46, height: 2)
        }
        .shadow(color: .black.opacity(0.25), radius: 2)
    }
}

private struct TeachCard: View {
    @Environment(ThemeStore.self) private var theme
    let event: EventItem
    let onCancel: () -> Void
    let save: () async -> Void
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("WHERE IS THIS?").font(.system(size: 10, weight: .semibold, design: Theme.design)).tracking(0.8).foregroundStyle(theme.accentColor)
            Text(event.location ?? event.title).font(.system(.headline, design: Theme.design))
            Text("Move the map until the cross is on the building. Every room there will land in the right place from now on, on all your devices.")
                .font(.system(.footnote, design: Theme.design)).foregroundStyle(Color.pencil)
            HStack {
                Button("Cancel", action: onCancel).buttonStyle(.bordered)
                Spacer()
                Button(busy ? "Saving…" : "This is it") {
                    busy = true
                    Task { await save(); busy = false }
                }
                .buttonStyle(.borderedProminent).tint(theme.accentColor).disabled(busy)
            }
        }
        .padding(14)
        .paperCard()
    }
}
