import CoreLocation
import MapKit
import Observation
import SwiftUI

/// Real travel times from Apple Maps (on the device, free), cached so moving the map around doesn't
/// re-ask. Apple limits how often an app may ask (roughly 50 a minute), so requests run one at a time
/// and a rough straight-line estimate fills in until the real one arrives.
@MainActor
@Observable
final class TravelTimes {
    /// One cache for the whole app (the Map, Today and the legs sent to Instinct share answers).
    static let shared = TravelTimes()

    struct Trip: Hashable {
        /// Seconds door to door.
        var seconds: TimeInterval
        var meters: CLLocationDistance
        /// True when Apple Maps answered; false for the straight-line estimate.
        var real: Bool
    }

    private(set) var cache: [String: Trip] = [:]
    private(set) var routes: [String: MKPolyline] = [:]
    /// Trips Apple Maps couldn't answer (offline, throttled, no route), asked again after a few minutes.
    private var failedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private var queue: [(key: String, run: () async -> Void)] = []
    private var draining = false
    /// Bumped when an answer arrives, so views that read a time redraw.
    private(set) var tick = 0

    private static func key(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: TravelMode) -> String {
        // ~10 m grid: walking a few steps doesn't need a new answer.
        String(format: "%.4f,%.4f>%.4f,%.4f@%@", a.latitude, a.longitude, b.latitude, b.longitude, mode.rawValue)
    }

    /// Straight-line distance with a detour factor, at typical speeds for each mode.
    static func estimate(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: TravelMode) -> Trip {
        let m = CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        let route = m * 1.3
        let s: TimeInterval = switch mode {
        case .walk: route / 1.35
        case .scooter: route / 5 + 120 // plus finding and unlocking one
        case .transit: route / 6 + 8 * 60 // average speed with the wait for a train or bus
        case .drive: route / 9 + 4 * 60 // city traffic plus parking
        }
        return Trip(seconds: max(60, s), meters: route, real: false)
    }

    /// The best answer so far: Apple Maps' when it has replied, otherwise the estimate. Safe to call while drawing.
    func trip(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: TravelMode) -> Trip {
        _ = tick
        return cache[Self.key(a, b, mode)] ?? Self.estimate(a, b, mode)
    }

    /// Asks Apple Maps for these trips (call from a task, not while drawing). Already-known ones are skipped.
    func prefetch(_ trips: [(CLLocationCoordinate2D, CLLocationCoordinate2D, TravelMode)], departure: Date? = nil) {
        for (a, b, mode) in trips {
            let k = Self.key(a, b, mode)
            if let f = failedAt[k], Date.now.timeIntervalSince(f) < 300 { continue }
            if cache[k] == nil { request(k, a, b, mode, departure) }
        }
    }

    /// Waits (up to `timeout`) until Apple Maps has answered these trips, or given up on them.
    func waitFor(_ trips: [(CLLocationCoordinate2D, CLLocationCoordinate2D, TravelMode)], timeout: TimeInterval) async {
        let keys = trips.map { Self.key($0.0, $0.1, $0.2) }
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline, keys.contains(where: { cache[$0] == nil && inFlight.contains($0) }) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        }
    }

    /// The walking or driving line between two points, once Apple Maps has drawn it.
    func route(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: TravelMode) -> MKPolyline? {
        _ = tick
        return routes[Self.key(a, b, mode == .drive ? .drive : .walk)]
    }

    private func request(_ k: String, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: TravelMode, _ departure: Date?) {
        guard !inFlight.contains(k) else { return }
        // Very short hops aren't worth a request: the estimate is good enough.
        let straight = CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        if straight < 120 {
            cache[k] = Self.estimate(a, b, mode)
            return
        }
        // Nothing sensible to route beyond ~150 km for an in-town planner.
        guard straight < 150_000 else { return }
        inFlight.insert(k)
        queue.append((k, { [weak self] in await self?.fetch(k, a, b, mode, departure) }))
        drain()
    }

    private func drain() {
        guard !draining else { return }
        draining = true
        Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                await job.run()
                // Spread requests out so Apple doesn't start refusing them (it allows about 50 a minute).
                try? await Task.sleep(for: .milliseconds(1300))
            }
            self?.draining = false
        }
    }

    private func fetch(_ k: String, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: TravelMode, _ departure: Date?) async {
        defer { inFlight.remove(k) }
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
        // Scooters ride roughly the walking route, at bike speed.
        req.transportType = mode == .transit ? .transit : mode == .drive ? .automobile : .walking
        if let departure, departure > .now { req.departureDate = departure }
        do {
            if mode == .transit {
                // Apple gives transit times but not transit routes to other apps.
                let eta = try await MKDirections(request: req).calculateETA()
                cache[k] = Trip(seconds: eta.expectedTravelTime, meters: eta.distance, real: true)
            } else {
                let res = try await MKDirections(request: req).calculate()
                guard let r = res.routes.first else { throw MKError(.directionsNotFound) }
                let seconds = mode == .scooter ? r.distance / 5 + 120 : r.expectedTravelTime
                cache[k] = Trip(seconds: seconds, meters: r.distance, real: true)
                routes[Self.key(a, b, mode == .drive ? .drive : .walk)] = r.polyline
            }
        } catch {
            // No route, offline, or Apple said slow down: the estimate stands in, and it's asked again later.
            failedAt[k] = .now
        }
        tick += 1
    }

    /// Text like "14 min" or "1 hr 5 min".
    static func text(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded()))
        if m < 60 { return "\(m) min" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) hr" : "\(h) hr \(r) min"
    }
}

// MARK: - Today's route: stops in time order, the legs between them, and how much time each leg leaves spare

struct DayStop: Identifiable, Hashable {
    enum Kind { case you, home, event }
    let id: String
    let kind: Kind
    let name: String
    let subtitle: String?
    let coordinate: CLLocationCoordinate2D
    let start: Date?
    let end: Date?
    var event: EventItem?
    /// 1, 2, 3… for events, shown on the pins.
    var number: Int?

    static func == (a: DayStop, b: DayStop) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct DayLeg: Identifiable, Hashable {
    let from: DayStop
    let to: DayStop
    /// The earliest you can set off: now, or when the previous thing ends.
    let departAfter: Date
    /// When you need to be there (nil for the trip home).
    let arriveBy: Date?
    /// The next thing starts before this one ends: you'd have to leave early, which isn't "late".
    var overlaps = false
    /// Something without a place (an online class, a call) happens in between, so the gap isn't free.
    var busyBetween = false
    var id: String { "\(from.id)>\(to.id)" }

    enum Verdict { case plenty, tight, late, open, overlap }

    /// Spare time for this leg with a given travel time (negative: you'd be late).
    func spare(_ travel: TimeInterval) -> TimeInterval? {
        arriveBy.map { $0.timeIntervalSince(departAfter) - travel }
    }

    func verdict(_ travel: TimeInterval) -> Verdict {
        if overlaps { return .overlap }
        guard let s = spare(travel) else { return .open }
        return s < 0 ? .late : s < 8 * 60 ? .tight : .plenty
    }

    /// When to set off to arrive with a couple of minutes to spare (never before you can leave). None when
    /// the two events overlap: there's no good time to leave, only "early".
    func leaveAt(_ travel: TimeInterval) -> Date? {
        guard !overlaps else { return nil }
        return arriveBy.map { max(departAfter, $0.addingTimeInterval(-travel - 3 * 60)) }
    }

    /// Free time on this leg big enough to do something with (at least 25 minutes beyond the trip).
    func freeTime(_ travel: TimeInterval) -> TimeInterval? {
        guard !overlaps, !busyBetween, let s = spare(travel), s >= 25 * 60 else { return nil }
        return s
    }

    static func == (a: DayLeg, b: DayLeg) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum DayPlan {
    /// Your position to ~100 m: close enough for travel times, and steady enough that walking a few
    /// steps doesn't ask Apple Maps again.
    static func rounded(_ c: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        .init(latitude: (c.latitude * 1000).rounded() / 1000, longitude: (c.longitude * 1000).rounded() / 1000)
    }

    /// Today's remaining timed events that have a place, plus where you start and home at the end.
    static func build(now: Date, me: CLLocation?, home: HomePlace?, events: [EventItem],
                      place: (EventItem) -> CLLocationCoordinate2D?) -> (stops: [DayStop], legs: [DayLeg]) {
        let timed = events
            .filter { !$0.allDay && $0.start != nil && ($0.effectiveEnd ?? .distantFuture) > now }
            .compactMap { e -> (EventItem, CLLocationCoordinate2D)? in place(e).map { (e, $0) } }
            .sorted { $0.0.start! < $1.0.start! }
        var stops: [DayStop] = []
        let homeCoord = home.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        // Start from the event you're at right now, or where you are, or home. If something has already
        // started but you're nowhere near it, start from you, so the leg there (and how late you are) shows.
        let happening = timed.first { $0.0.isHappening(now) }
        let farFromIt = happening.map { h in
            me.map { $0.distance(from: CLLocation(latitude: h.1.latitude, longitude: h.1.longitude)) > 300 } ?? false
        } ?? false
        if happening == nil || farFromIt {
            if let me {
                stops.append(DayStop(id: "you", kind: .you, name: "You", subtitle: "Where you are now", coordinate: rounded(me.coordinate), start: nil, end: nil))
            } else if let homeCoord {
                stops.append(DayStop(id: "home-start", kind: .home, name: home?.label.isEmpty == false ? home!.label : "Home",
                                     subtitle: home?.address, coordinate: homeCoord, start: nil, end: nil))
            }
        }
        for (i, pair) in timed.enumerated() {
            let (e, c) = pair
            let when = e.start.map(Fmt.time) ?? ""
            stops.append(DayStop(id: "ev-\(e.id)", kind: .event, name: e.title,
                                 subtitle: [when, e.location].compactMap { $0 }.joined(separator: " · "),
                                 coordinate: c, start: e.start, end: e.effectiveEnd, event: e, number: i + 1))
        }
        if let homeCoord, !timed.isEmpty {
            stops.append(DayStop(id: "home-end", kind: .home, name: "Home", subtitle: home?.address, coordinate: homeCoord, start: nil, end: nil))
        }
        // Timed things with no place still take up time.
        let unplaced = events.filter { e in !e.allDay && e.start != nil && place(e) == nil && (e.effectiveEnd ?? .distantFuture) > now }
        var legs: [DayLeg] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            var depart = max(now, a.end ?? now)
            // Only two events can overlap (you and home have no end). Then you'd leave the first one early, at the latest
            // when the second starts.
            let overlaps = a.kind == .event && a.end != nil && b.start != nil && b.start! < a.end!
            if overlaps { depart = max(now, b.start!) }
            // Something without a place in between (an online class, a call) holds you until it ends.
            let windowEnd = b.start ?? .distantFuture
            let busy = unplaced.filter { e in e.start! < windowEnd && (e.effectiveEnd ?? e.start!) > depart }
            if !overlaps, let lastEnd = busy.compactMap(\.effectiveEnd).max() { depart = max(depart, min(lastEnd, windowEnd)) }
            var leg = DayLeg(from: a, to: b, departAfter: depart, arriveBy: b.start)
            leg.overlaps = overlaps
            leg.busyBetween = !busy.isEmpty
            legs.append(leg)
        }
        return (stops, legs)
    }
}

// MARK: - "Fits before…": everywhere you can stop on the way and still be on time

enum StopZone {
    /// The region where from → place → to plus a stay fits in the time you have, walking.
    /// It's an ellipse with the two ends as its foci. nil when there's no time for a stop at all.
    static func ellipse(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D, budget: TimeInterval, stay: TimeInterval,
                        speed: Double = 1.35, detour: Double = 1.3) -> [CLLocationCoordinate2D]? {
        let reach = max(0, budget - stay) * speed / detour // metres of straight line you can afford in total
        let la = CLLocation(latitude: a.latitude, longitude: a.longitude), lb = CLLocation(latitude: b.latitude, longitude: b.longitude)
        let focal = la.distance(from: lb)
        guard reach > focal + 40 else { return nil }
        let semiMajor = reach / 2
        let semiMinor = sqrt(max(semiMajor * semiMajor - (focal / 2) * (focal / 2), 1))
        // A flat local grid around the midpoint is accurate enough at city scale.
        let mid = CLLocationCoordinate2D(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
        let mPerLat = 111_320.0, mPerLon = 111_320.0 * cos(mid.latitude * .pi / 180)
        let dx = (b.longitude - a.longitude) * mPerLon, dy = (b.latitude - a.latitude) * mPerLat
        let angle = focal < 1 ? 0 : atan2(dy, dx)
        return (0..<72).map { i in
            let t = Double(i) / 72 * 2 * .pi
            let x = semiMajor * cos(t), y = semiMinor * sin(t)
            let rx = x * cos(angle) - y * sin(angle), ry = x * sin(angle) + y * cos(angle)
            return CLLocationCoordinate2D(latitude: mid.latitude + ry / mPerLat, longitude: mid.longitude + rx / mPerLon)
        }
    }

    /// Minutes to spare if you stop at `p` (walking; real times once Apple Maps has answered). Negative: it doesn't fit.
    @MainActor static func spare(from a: CLLocationCoordinate2D, via p: CLLocationCoordinate2D, to b: CLLocationCoordinate2D,
                      budget: TimeInterval, stay: TimeInterval, times: TravelTimes) -> TimeInterval {
        budget - stay - times.trip(a, p, .walk).seconds - times.trip(p, b, .walk).seconds
    }
}

// MARK: - Errands: to-dos that need a place, matched to a kind of shop

struct ErrandKind: Hashable {
    let label: String
    let symbol: String
    /// What to search Apple Maps for.
    let query: String
    let categories: [MKPointOfInterestCategory]

    static let all: [(words: [String], kind: ErrandKind)] = [
        (["prescription", "pharmacy", "meds", "medicine", "walgreens", "cvs", "refill", "advil", "tylenol"],
         ErrandKind(label: "Pharmacy", symbol: "cross.case.fill", query: "pharmacy", categories: [.pharmacy])),
        (["groceries", "grocery", "milk", "eggs", "bread", "trader joe", "jewel", "whole foods", "snacks", "fruit"],
         ErrandKind(label: "Groceries", symbol: "cart.fill", query: "grocery store", categories: [.foodMarket])),
        (["cash", "atm", "deposit", "bank"],
         ErrandKind(label: "ATM", symbol: "banknote.fill", query: "ATM", categories: [.atm, .bank])),
        (["mail a", "mail the", "ship package", "mail package", "return package", "return box", "drop off package", "post office", "stamps", "usps", "ups store", "fedex"],
         ErrandKind(label: "Post office", symbol: "shippingbox.fill", query: "post office", categories: [.postOffice])),
        (["print", "printer", "poster", "copies"],
         ErrandKind(label: "Printing", symbol: "printer.fill", query: "print shop", categories: [])),
        (["coffee", "latte"],
         ErrandKind(label: "Coffee", symbol: "cup.and.saucer.fill", query: "coffee", categories: [.cafe])),
        (["gas", "fuel", "fill up"],
         ErrandKind(label: "Gas", symbol: "fuelpump.fill", query: "gas station", categories: [.gasStation])),
        (["library book", "library books", "return book", "return books", "library"],
         ErrandKind(label: "Library", symbol: "books.vertical.fill", query: "library", categories: [.library])),
        (["gym", "workout"],
         ErrandKind(label: "Gym", symbol: "dumbbell.fill", query: "gym", categories: [.fitnessCenter])),
        (["laundry", "dry clean"],
         ErrandKind(label: "Laundry", symbol: "washer.fill", query: "laundromat", categories: [.laundry])),
    ]

    /// The kind of place a to-do needs, if its title says so ("Pick up prescription" → Pharmacy).
    /// Whole words only, so "email" isn't a trip to the post office.
    static func match(_ title: String) -> ErrandKind? {
        let t = " " + title.lowercased().replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression) + " "
        // Phrases first ("return book" is the library, not the post office's "return").
        if let hit = all.first(where: { entry in entry.words.contains { $0.contains(" ") && t.contains(" \($0) ") } }) { return hit.kind }
        return all.first { entry in entry.words.contains { !$0.contains(" ") && t.contains(" \($0) ") } }?.kind
    }
}

struct Errand: Identifiable, Hashable {
    let todo: TodoItem
    let kind: ErrandKind
    var id: String { todo.id }
}

// MARK: - Sending today's legs to Instinct

/// Works out today's legs with real times and sends them to the bridge, so Instinct's leave-by times
/// (and its "you'll be late" warnings) use Apple Maps' answers instead of guesses.
@MainActor
enum TravelSync {
    static func eventKey(_ s: DayStop) -> String {
        switch s.kind {
        case .you: "you"
        case .home: "home"
        case .event: "\(String((s.event?.title ?? s.name).prefix(100)))|\(s.start?.ISO8601Format() ?? "")"
        }
    }

    /// Today's date where Instinct keeps its day (America/Chicago), whatever timezone the phone is in.
    static var bridgeDate: String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        let c = cal.dateComponents([.year, .month, .day], from: .now)
        return String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }

    static func run(store: AppStore, places: PlaceResolver, mode: TravelMode = Prefs.travel) async {
        let plan = DayPlan.build(now: .now, me: store.location.last, home: store.settings?.home, events: store.today?.schedule ?? []) { places.coordinate(for: $0) }
        guard !plan.legs.isEmpty else { return }
        let times = TravelTimes.shared
        let trips = plan.legs.prefix(8).map { ($0.from.coordinate, $0.to.coordinate, mode) }
        times.prefetch(Array(trips))
        // Wait for Apple Maps' answers (requests are spaced out), but not forever.
        await times.waitFor(Array(trips), timeout: 25)
        if Task.isCancelled { return }
        var payload: [[String: Any]] = []
        var key = mode.rawValue
        for leg in plan.legs.prefix(8) {
            let t = times.trip(leg.from.coordinate, leg.to.coordinate, mode)
            var row: [String: Any] = [
                "from": ["key": eventKey(leg.from), "label": String(leg.from.name.prefix(120))],
                "to": ["key": eventKey(leg.to), "label": String(leg.to.name.prefix(120))],
                "mode": mode.rawValue,
                "travel_s": min(21_600, max(0, Int(t.seconds.rounded()))),
                "distance_m": min(500_000, max(0, Int(t.meters.rounded()))),
                "depart_after": leg.departAfter.ISO8601Format(),
                "real": t.real,
            ]
            if let a = leg.arriveBy { row["arrive_by"] = a.ISO8601Format() }
            if let l = leg.leaveAt(t.seconds) { row["leave_at"] = l.ISO8601Format() }
            // Overlapping events aren't "late": you'd have to leave one early, and that's not news for Instinct.
            if let s = leg.spare(t.seconds), !leg.overlaps { row["spare_s"] = min(86_400, max(-43_200, Int(s.rounded()))) }
            payload.append(row)
            // Minutes are enough to tell whether anything changed.
            key += "|\(eventKey(leg.from))>\(eventKey(leg.to)):\(Int(t.seconds / 60)):\(t.real)"
        }
        await store.uploadTravelLegs(payload, key: key, date: bridgeDate)
    }
}
