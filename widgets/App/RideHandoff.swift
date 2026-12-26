import CoreLocation
import Foundation

/// Hands a trip to the app you'd use anyway: Uber with the drop-off filled in, or Lime.
/// You confirm and pay there; nothing is ordered from inside Instinct. (The agent path, "Ask Instinct
/// for a ride", stays the primary one: this is for when you'd rather tap through yourself.)
enum RideHandoff {
    /// Uber's universal link: the app opens on the pickup screen, or the web does without it.
    static func uberURL(to c: CLLocationCoordinate2D, name: String, address: String?) -> URL? {
        var comps = URLComponents(string: "https://m.uber.com/ul/")!
        var items = [
            URLQueryItem(name: "action", value: "setPickup"),
            URLQueryItem(name: "pickup", value: "my_location"),
            URLQueryItem(name: "dropoff[latitude]", value: String(format: "%.6f", c.latitude)),
            URLQueryItem(name: "dropoff[longitude]", value: String(format: "%.6f", c.longitude)),
            URLQueryItem(name: "dropoff[nickname]", value: String(name.prefix(60))),
        ]
        if let address { items.append(URLQueryItem(name: "dropoff[formatted_address]", value: String(address.prefix(120)))) }
        comps.queryItems = items
        return comps.url
    }

    @MainActor static func openUber(to c: CLLocationCoordinate2D, name: String, address: String?) {
        guard let url = uberURL(to: c, name: name, address: address) else { return }
        Platform.open(url)
    }
}
