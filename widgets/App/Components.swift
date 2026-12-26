import MapKit
import SwiftUI

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
    }
}

struct SectionHeader: View {
    let title: String
    let symbol: String
    var trailing: AnyView?
    var body: some View {
        if Theme.notebookStyle {
            // A quiet serif heading with a thin rule, like a notebook section.
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(.title3, design: .serif).weight(.semibold))
                    Spacer()
                    trailing
                }
                Rectangle().fill(Color.rule).frame(height: 0.75)
            }
            .padding(.top, 14)
            .accessibilityElement(children: .combine)
        } else {
            // Calm: a quiet label, so sections separate without shouting.
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased())
                    .font(.footnote.weight(.semibold))
                    .tracking(1.1)
                    .foregroundStyle(Color.pencil)
                Spacer()
                trailing
            }
            .padding(.top, 22)
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

struct TintedIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(.tint)
            configuration.title
        }
    }
}

/// Green pulsing "Live" pill (grey "Offline" after a minute without a sync).
struct LivePill: View {
    let lastSync: Date?
    @State private var pulse = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { ctx in
            let live = lastSync.map { ctx.date.timeIntervalSince($0) < 60 } ?? false
            HStack(spacing: 6) {
                Circle().fill(live ? .green : .gray).frame(width: 8, height: 8)
                    .overlay(Circle().stroke(live ? .green : .clear, lineWidth: 2).scaleEffect(pulse ? 2.3 : 1).opacity(pulse ? 0 : 0.8))
                Text(live ? "Live" : "Offline").font(.caption.weight(.semibold)).foregroundStyle(live ? .primary : .secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.cardBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.rule, lineWidth: 0.75))
            .accessibilityElement(children: .combine)
        }
        .onAppear { withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true } }
    }
}

/// What Instinct is doing right now; tap for recent activity.
struct StatusStrip: View {
    @Environment(AppStore.self) private var store
    let status: StatusItem
    let now: Date
    @State private var open = false
    @State private var recent: [StatusItem] = []

    var body: some View {
        let stale = status.isStale(now)
        let busy = !stale && (status.state == "working" || status.state == "waiting")
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { open.toggle() }
                if open, let creds = store.creds {
                    Task { recent = (try? await AppAPI(creds: creds).status().recent.items) ?? [] }
                }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(stale || status.state == "idle" ? AnyShapeStyle(Color.gray) : status.state == "error" ? AnyShapeStyle(.red) : status.state == "done" ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                        .frame(width: 8, height: 8)
                        .opacity(busy ? 1 : 0.9)
                    // Old news is labelled as old: a stale "working" or "done" never reads as the current state.
                    Text(stale ? "Last update: \(status.label)" : status.label).font(.subheadline.weight(.semibold)).lineLimit(1)
                        .foregroundStyle(stale ? .secondary : .primary)
                    Spacer()
                    Text(stale ? "last update \(Fmt.ago(status.updatedAt, now: now))" : Fmt.ago(status.updatedAt, now: now))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if let d = status.detail, !stale { Text(d).font(.caption).foregroundStyle(.secondary).padding(.leading, 16) }
            if open {
                if stale {
                    Text("No update from your agent for a while. This doesn't mean the work finished.")
                        .font(.caption).foregroundStyle(.orange).padding(.leading, 16)
                }
                Button { store.activitySection = .requests; store.showingActivity = true } label: {
                    Label("Requests and delivery", systemImage: "tray.full").font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.tint).padding(.leading, 16)
                ForEach(Array(recent.enumerated()), id: \.offset) { _, r in
                    HStack {
                        Text(r.label).lineLimit(1)
                        Spacer()
                        Text(Fmt.time(r.updatedAt))
                    }
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
                }
            }
        }
        .padding(12)
        .paperCard()
        .opacity(stale ? 0.75 : 1)
    }
}

/// Bottom toast with an optional Undo.
struct ToastView: View {
    @Environment(AppStore.self) private var store
    let toast: AppStore.Toast

    var body: some View {
        HStack(spacing: 14) {
            Text(toast.text).lineLimit(2).multilineTextAlignment(.leading)
            if let undo = toast.undo {
                Button("Undo") {
                    store.toast = nil
                    undo()
                }
                .fontWeight(.semibold)
                .foregroundStyle(.tint)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .paperCard()
        .padding(.horizontal, 16)
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        .task(id: toast.id) {
            try? await Task.sleep(for: .seconds(toast.undo == nil ? 3 : 8))
            if store.toast?.id == toast.id { withAnimation { store.toast = nil } }
        }
    }
}

// MARK: - Directions (Apple Maps, or Google Maps if you prefer)

enum TravelMode: String, CaseIterable, Identifiable {
    case walk, transit, drive, scooter
    var id: Self { self }
    var label: String { self == .scooter ? "Lime scooter" : rawValue.capitalized }
    /// Fits the four-way picker on the map card.
    var shortLabel: String { self == .scooter ? "Scooter" : label }
    var appleFlag: String { self == .walk ? "w" : self == .transit ? "r" : "d" }
    var googleMode: String {
        switch self {
        case .walk: "walking"
        case .transit: "transit"
        case .drive: "driving"
        case .scooter: "bicycling"
        }
    }
    var mkMode: String {
        switch self {
        case .walk: MKLaunchOptionsDirectionsModeWalking
        case .transit: MKLaunchOptionsDirectionsModeTransit
        case .drive: MKLaunchOptionsDirectionsModeDriving
        // Scooters ride bike lanes, so cycling directions are the right route.
        case .scooter: MKLaunchOptionsDirectionsModeCycling
        }
    }
}

/// Opens the Lime app. lime.bike is a universal link Lime registers for its app (com.limebike) on
/// every path, so iOS hands it straight to the app; without Lime installed, show it on the App Store.
enum Lime {
    static let app = URL(string: "https://lime.bike/")!
    static let appStore = URL(string: "https://apps.apple.com/app/id1199780189")!

    @MainActor static func open() {
        #if os(iOS)
        UIApplication.shared.open(app, options: [.universalLinksOnly: true]) { opened in
            if !opened { UIApplication.shared.open(appStore) }
        }
        #else
        Platform.open(appStore)
        #endif
    }
}

enum Prefs {
    static var defaults: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }
    static var travel: TravelMode {
        get { TravelMode(rawValue: defaults.string(forKey: "travelMode") ?? "") ?? .walk }
        set { defaults.set(newValue.rawValue, forKey: "travelMode") }
    }
    static var useGoogle: Bool {
        get { defaults.string(forKey: "mapsApp") == "google" }
        set { defaults.set(newValue ? "google" : "apple", forKey: "mapsApp") }
    }
    static var shareRideLocation: Bool {
        get { defaults.object(forKey: "shareRideLocation") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "shareRideLocation") }
    }
}

struct Destination: Hashable {
    var name: String
    var coordinate: CLLocationCoordinate2D?
    var address: String?

    static func == (a: Destination, b: Destination) -> Bool { a.name == b.name && a.address == b.address && a.coordinate?.latitude == b.coordinate?.latitude }
    func hash(into h: inout Hasher) { h.combine(name); h.combine(address) }

    @MainActor
    func open(_ mode: TravelMode = Prefs.travel) {
        if Prefs.useGoogle {
            let target = coordinate.map { "\($0.latitude),\($0.longitude)" } ?? address ?? name
            if let url = URL(string: "https://www.google.com/maps/dir/?api=1&destination=\(target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&travelmode=\(mode.googleMode)") {
                Platform.open(url)
            }
            return
        }
        if let c = coordinate {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
            item.name = name
            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: mode.mkMode])
        } else if mode == .scooter {
            // The Maps web link has no documented cycling option, so look the place up first.
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = address ?? name
            Task { @MainActor in
                if let item = try? await MKLocalSearch(request: req).start().mapItems.first {
                    item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: mode.mkMode])
                } else {
                    var d = self
                    d.coordinate = nil
                    d.open(.walk)
                }
            }
        } else if let q = (address ?? name).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://maps.apple.com/?daddr=\(q)&dirflg=\(mode.appleFlag)") {
            Platform.open(url)
        }
    }
}

struct DirectionsButton: View {
    let destination: Destination
    var label = "Go"
    var mode: TravelMode?

    var body: some View {
        Button { destination.open(mode ?? Prefs.travel) } label: {
            Label(label, systemImage: "location.north.line.fill").font(.footnote.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityLabel("\(label): directions to \(destination.name)")
    }
}

/// "0.6 mi · ~12 min walk" (straight-line estimate; Apple Maps gives the real route).
enum Distance {
    static func text(_ meters: CLLocationDistance) -> String {
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.numberFormatter.maximumFractionDigits = meters < 16000 ? 1 : 0
        let usesMiles = Locale.current.measurementSystem != .metric
        if usesMiles {
            let ft = meters * 3.281
            if ft < 700 { return "\(max(50, Int((ft / 50).rounded()) * 50)) ft" }
            return f.string(from: Measurement(value: meters / 1609.34, unit: UnitLength.miles))
        }
        if meters < 950 { return "\(max(50, Int((meters / 50).rounded()) * 50)) m" }
        return f.string(from: Measurement(value: meters / 1000, unit: UnitLength.kilometers))
    }

    static func eta(_ meters: CLLocationDistance, mode: TravelMode = Prefs.travel) -> String {
        if mode == .scooter, meters > 300, meters < 15_000 {
            // ~11 mph average with stops, plus a couple of minutes to find and unlock one.
            return "~\(Int((meters * 1.25 / 5 / 60 + 2).rounded())) min by scooter"
        }
        let walk = Int((meters * 1.25 / 1.35 / 60).rounded())
        if walk <= 35 { return "~\(max(1, walk)) min walk" }
        return "~\(Int((meters * 1.3 / 9 / 60 + 3).rounded())) min drive"
    }

    static func fromYou(_ c: CLLocationCoordinate2D?, _ me: CLLocation?, mode: TravelMode = Prefs.travel) -> String? {
        guard let c, let me else { return nil }
        let m = me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        // A place hundreds of miles away is almost certainly a wrong match (or you're travelling).
        guard m < 150_000 else { return nil }
        return "\(text(m)) · \(eta(m, mode: mode))"
    }
}
