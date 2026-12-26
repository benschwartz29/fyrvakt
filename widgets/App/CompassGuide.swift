#if os(iOS)
import ActivityKit
import CoreLocation
import Observation
import SwiftUI

/// "Point the way": a Live Activity with an arrow toward a place, like a compass waypoint.
///
/// A free Apple account can't push updates to a Live Activity, so the app keeps it turning itself:
/// while guiding, it tracks your location (and which way the phone points) in the background, with the
/// blue location pill showing, and updates the arrow and distance. It stops when you arrive, when you
/// tap End, or after 3 hours.
@MainActor
@Observable
final class CompassGuide: NSObject, CLLocationManagerDelegate {
    static let shared = CompassGuide()

    struct Target: Codable, Equatable {
        var id: String
        var name: String
        var subtitle: String?
        var lat: Double
        var lon: Double
        var symbol: String?
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    }

    private(set) var target: Target?
    private(set) var distance: CLLocationDistance?
    /// Degrees clockwise from straight up to turn the arrow.
    private(set) var arrow: Double?
    /// heading | course | north
    private(set) var reference = "north"
    private(set) var arrived = false
    private(set) var startedAt: Date?
    /// The last place it pointed to, kept after it stops so the sheet can still say where.
    private(set) var lastName: String?
    /// Why it stopped, when it stopped on its own (nil while guiding or after you tapped End).
    private(set) var stopReason: StopReason?

    enum StopReason {
        case arrived, timedOut, noLocation, noFix
        var text: String {
            switch self {
            case .arrived: "You're here."
            case .timedOut: "Stopped after 3 hours."
            case .noLocation: "Stopped: location is off for Fyrvakt."
            case .noFix: "Stopped: couldn't get a GPS fix. Try again outside or near a window."
            }
        }
    }

    private let manager = CLLocationManager()
    private var location: CLLocation?
    private var heading: CLHeading?
    private var activity: Activity<InstinctActivityAttributes>?
    private var watcher: Task<Void, Never>?
    /// Ends guidance after maxDuration, and re-sends the arrow every so often so the card never goes stale
    /// while you stand still (the 4 m / 4° filters mean no new events then).
    private var clock: Task<Void, Never>?
    /// A change that came too soon after the last update is sent a moment later, not dropped.
    private var trailing: Task<Void, Never>?
    private var lastPushed: (at: Date, arrow: Double?, distance: Double?)?
    private static let maxDuration: TimeInterval = 3 * 3600

    var isGuiding: Bool { target != nil }

    /// After the app was closed mid-trip, its compass card is left on the Lock Screen with nothing turning
    /// it. Take down any this launch isn't driving.
    static func cleanUpOrphans() {
        let mine = shared.activity?.id
        for a in Activity<InstinctActivityAttributes>.activities where a.attributes.kind == .compass && a.id != mine {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    override private init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 4
        manager.headingFilter = 4
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    // MARK: Start and stop

    /// Starts guiding to a place (the app must be on screen, which iOS requires to start a Live Activity).
    /// Returns an error to show, or nil.
    func start(_ t: Target) -> String? {
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            return "Fyrvakt can't see your location. Turn it on in Settings → Fyrvakt → Location."
        }
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        // With approximate location the fixes are a kilometre or more off: no use for an arrow.
        if manager.accuracyAuthorization == .reducedAccuracy {
            return "Point the way needs Precise Location. Turn it on in Settings → Fyrvakt → Location."
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return "Live Activities are off. Turn them on in Settings → Fyrvakt → Live Activities."
        }
        stop(silently: true)
        // Never two compass cards: take down any left from before.
        for a in Activity<InstinctActivityAttributes>.activities where a.attributes.kind == .compass {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        target = t
        lastName = t.name
        stopReason = nil
        arrived = false
        startedAt = .now
        distance = nil
        arrow = nil
        lastPushed = nil
        let attrs = InstinctActivityAttributes(kind: .compass, itemId: t.id, startedAt: .now)
        do {
            activity = try Activity.request(attributes: attrs, content: .init(state: state(), staleDate: .now.addingTimeInterval(120)), pushType: nil)
        } catch {
            target = nil
            return "Couldn't start it: \(error.localizedDescription)"
        }
        // Keep working with the phone locked; the blue pill shows it's on.
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        // Only a recent, decent fix: an old cached one could even count as already arrived.
        if let last = manager.location, last.horizontalAccuracy >= 0, last.horizontalAccuracy < 150, -last.timestamp.timeIntervalSinceNow < 30 {
            location = last
            recompute()
        }
        watchActivity()
        startClock()
        return nil
    }

    /// Stops tracking and takes the Live Activity down.
    func stop(silently: Bool = false, reason: StopReason? = nil) {
        if !silently { stopReason = reason }
        watcher?.cancel()
        watcher = nil
        clock?.cancel()
        clock = nil
        trailing?.cancel()
        trailing = nil
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        manager.allowsBackgroundLocationUpdates = false
        if let a = activity {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
        if !silently { target = nil }
        heading = nil
    }

    /// Ended from the Lock Screen (End, or swiped away): stop tracking too.
    private func watchActivity() {
        guard let a = activity else { return }
        watcher = Task { [weak self] in
            for await s in a.activityStateUpdates where s == .ended || s == .dismissed {
                guard let self, self.activity?.id == a.id else { return }
                self.activity = nil
                self.stop()
                return
            }
        }
    }

    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled, self.isGuiding else { return }
                if let s = self.startedAt, Date.now.timeIntervalSince(s) > Self.maxDuration { self.stop(reason: .timedOut); return }
                // A minute with no usable fix (indoors, underground): say so rather than spin forever.
                if self.location == nil, let s = self.startedAt, Date.now.timeIntervalSince(s) >= 55 { self.stop(reason: .noFix); return }
                self.push(force: true)
            }
        }
    }

    // MARK: Updates

    /// Location turned off or denied for Instinct: nothing to point with, so stop (and say so on the card).
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if status == .denied || status == .restricted, self.isGuiding { self.stop(reason: .noLocation) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if (error as? CLError)?.code == .denied, self.isGuiding { self.stop(reason: .noLocation) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            // A fix that's old or very rough doesn't help point the way.
            guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 150, -loc.timestamp.timeIntervalSinceNow < 30 else { return }
            self.location = loc
            self.recompute()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        Task { @MainActor in
            guard newHeading.headingAccuracy >= 0 else { return }
            self.heading = newHeading
            self.recompute()
        }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { false }

    private func recompute() {
        guard let t = target, let me = location else { return }
        if let s = startedAt, Date.now.timeIntervalSince(s) > Self.maxDuration { stop(reason: .timedOut); return }
        let dest = CLLocation(latitude: t.lat, longitude: t.lon)
        let d = me.distance(from: dest)
        distance = d
        let bearing = Self.bearing(from: me.coordinate, to: t.coordinate)
        // Prefer where the phone points; when that's unknown, the way you're walking; else plain north.
        // Heading events only come when the phone turns (4° filter), so a steady phone keeps its last one for a while.
        if let h = heading, -h.timestamp.timeIntervalSinceNow < 120 {
            let dir = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
            arrow = Self.normalize(bearing - dir)
            reference = "heading"
        } else if me.course >= 0, me.speed > 0.6 {
            arrow = Self.normalize(bearing - me.course)
            reference = "course"
        } else {
            arrow = bearing
            reference = "north"
        }
        // Close enough: within 20 m, or within the GPS's own margin when it's rough.
        if d < max(20, min(me.horizontalAccuracy, 50)) { arrive(); return }
        push()
    }

    private func arrive() {
        guard !arrived, let a = activity else { return }
        arrived = true
        stopReason = .arrived
        Platform.success()
        let final = state()
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        manager.allowsBackgroundLocationUpdates = false
        watcher?.cancel()
        watcher = nil
        clock?.cancel()
        clock = nil
        trailing?.cancel()
        trailing = nil
        activity = nil
        Task { await a.end(.init(state: final, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(120))) }
        target = nil
    }

    /// Updates the Live Activity when the arrow or distance has changed enough to notice (at most every 1.5 s;
    /// a change that comes sooner is sent once the 1.5 s are up). `force` re-sends as-is to keep it fresh.
    private func push(force: Bool = false) {
        guard let a = activity else { return }
        let now = Date.now
        if let last = lastPushed, !force {
            let turned = abs(Self.normalize((arrow ?? 0) - (last.arrow ?? 0) + 180) - 180)
            let moved = abs((distance ?? 0) - (last.distance ?? 0))
            let elapsed = now.timeIntervalSince(last.at)
            guard turned >= 8 || moved >= max(8, (distance ?? 0) * 0.04) || elapsed > 20 || (arrow == nil) != (last.arrow == nil) else { return }
            if elapsed < 1.5 {
                if trailing == nil {
                    trailing = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(1.5 - elapsed))
                        guard let self, !Task.isCancelled else { return }
                        self.trailing = nil
                        self.push()
                    }
                }
                return
            }
        }
        trailing?.cancel()
        trailing = nil
        lastPushed = (now, arrow, distance)
        let content = ActivityContent(state: state(), staleDate: now.addingTimeInterval(120))
        Task { await a.update(content) }
    }

    private func state() -> InstinctActivityAttributes.ContentState {
        .init(title: target?.name ?? "Destination", subtitle: target?.subtitle, target: nil, status: nil, note: nil, updatedAt: .now,
              symbol: target?.symbol, arrow: arrow, distance: distance, reference: reference, arrived: arrived)
    }

    // MARK: Maths

    /// Initial great-circle bearing, degrees clockwise from true north.
    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let φ1 = a.latitude * .pi / 180, φ2 = b.latitude * .pi / 180
        let Δλ = (b.longitude - a.longitude) * .pi / 180
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return normalize(atan2(y, x) * 180 / .pi)
    }

    static func normalize(_ d: Double) -> Double {
        let r = d.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}

// MARK: - In the app: the same compass, full size

struct CompassSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeStore.self) private var theme
    private var guide: CompassGuide { CompassGuide.shared }
    /// The arrow angle without the jump at 360°, so it turns the short way (358° → 2° is 4°, not 356°).
    @State private var shown: Double?

    var body: some View {
        VStack(spacing: 22) {
            Capsule().fill(Color.rule).frame(width: 36, height: 4).padding(.top, 8)
            Text(guide.arrived ? "YOU'RE HERE" : guide.isGuiding ? "POINTING THE WAY" : "STOPPED")
                .font(.system(size: 11, weight: .semibold, design: Theme.design)).tracking(1).foregroundStyle(theme.accentColor)
            Text(guide.target?.name ?? guide.lastName ?? "Point the way")
                .font(.system(size: 26, weight: .medium, design: Theme.design)).multilineTextAlignment(.center).lineLimit(2)
            LACompassDial(arrow: shown ?? guide.arrow, reference: guide.reference, tint: theme.accentColor, size: 210, arrived: guide.arrived)
                .padding(18)
                .background(Color(red: 0.12, green: 0.115, blue: 0.11), in: Circle())
                .animation(.easeOut(duration: 0.3), value: shown)
                .onChange(of: guide.arrow, initial: true) { _, new in
                    guard let new else { shown = nil; return }
                    guard let old = shown else { shown = new; return }
                    let delta = (new - old).truncatingRemainder(dividingBy: 360)
                    shown = old + (delta > 180 ? delta - 360 : delta < -180 ? delta + 360 : delta)
                }
            VStack(spacing: 4) {
                if guide.isGuiding || guide.arrived {
                    Text(guide.arrived ? "Here" : guide.distance.map(LACompass.distance) ?? "Finding you…")
                        .font(.system(size: 34, weight: .semibold, design: Theme.design)).monospacedDigit()
                    Text(LACompass.words(guide.arrow, reference: guide.reference, arrived: guide.arrived))
                        .font(.system(.body, design: Theme.design)).foregroundStyle(Color.pencil)
                } else {
                    Text(guide.stopReason?.text ?? "Ended.")
                        .font(.system(.body, design: Theme.design)).foregroundStyle(Color.pencil).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 24)
            if guide.isGuiding {
                Text("It's on your Lock Screen too. The arrow keeps turning with the phone locked, and it ends when you get there.")
                    .font(.system(.footnote, design: Theme.design).italic()).foregroundStyle(Color.pencil)
                    .multilineTextAlignment(.center).padding(.horizontal, 24)
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Button { dismiss() } label: { Text(guide.isGuiding ? "Keep going" : "Done").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large)
                if guide.isGuiding {
                    Button(role: .destructive) { guide.stop(); dismiss() } label: { Text("End").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                }
            }
            .padding(.horizontal).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
        .background(Color.groupedBackground)
        .notebookType()
    }
}
#endif
