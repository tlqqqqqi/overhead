import CoreLocation
import Foundation
import MapKit

enum WeatherLocationResult: Equatable {
    case located(WeatherCoordinate)
    /// Location access is off for Overhead (or restricted): the typed city is the fallback.
    case denied
    /// No fix in time, or location services failed.
    case unavailable
}

/// Where the Mac is; Core Location in the app, a fake in tests.
@MainActor
protocol WeatherLocating: AnyObject {
    /// Whether asking would show the system prompt (not determined yet).
    var needsPermission: Bool { get }
    /// One fix. Asks for permission the first time (the only prompt), never again after that.
    func locate() async -> WeatherLocationResult
}

/// A one-shot `requestLocation()` per refresh at kilometre accuracy; no continuous updates.
/// Asks for When In Use access once, the first time it is called.
@MainActor
final class CoreLocationWeatherLocator: NSObject, WeatherLocating, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<WeatherLocationResult, Never>] = []
    private var awaitingAuthorization = false
    private var timeout: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var needsPermission: Bool { manager.authorizationStatus == .notDetermined }

    func locate() async -> WeatherLocationResult {
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
            guard waiting.count == 1 else { return }   // one request serves every caller
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                self?.finish(.unavailable)
            }
            start()
        }
    }

    private func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            awaitingAuthorization = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            finish(.denied)
        default:
            manager.requestLocation()
        }
    }

    private func finish(_ result: WeatherLocationResult) {
        timeout?.cancel()
        timeout = nil
        awaitingAuthorization = false
        let pending = waiting
        waiting = []
        pending.forEach { $0.resume(returning: result) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let decided = manager.authorizationStatus != .notDetermined
        MainActor.assumeIsolated {
            guard awaitingAuthorization, decided else { return }
            awaitingAuthorization = false
            start()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let coordinate = WeatherCoordinate(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        MainActor.assumeIsolated { finish(.located(coordinate)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        MainActor.assumeIsolated { finish(denied ? .denied : .unavailable) }
    }
}

/// Names a coordinate ("Mitte", "Berlin"); MapKit in the app, a fake in tests.
@MainActor
protocol WeatherPlaceNaming: AnyObject {
    /// The city for the coordinate, or nil when there is none or the lookup failed.
    func placeName(at coordinate: WeatherCoordinate) async -> String?
}

/// Reverse geocoding with MapKit's `MKReverseGeocodingRequest` (macOS 26; CLGeocoder is
/// deprecated): Apple's own service, no extra web API. Asked once per place, not per refresh.
@MainActor
final class MapKitWeatherPlaceNamer: WeatherPlaceNaming {
    func placeName(at coordinate: WeatherCoordinate) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first else { return nil }
        return item.addressRepresentations?.cityName
    }
}
