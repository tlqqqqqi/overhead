import Foundation
@testable import Overhead

/// Open-Meteo responses and fakes for the Weather tests. Coordinates are public test places.
enum WeatherFixture {
    static let berlin = WeatherCoordinate(latitude: 52.52, longitude: 13.41)
    static let start = Date(timeIntervalSince1970: 1_796_725_800)   // 2026-12-08 ~12:10 Berlin

    /// A forecast in the API's shape: hourly from `start`'s hour, `rain` per hour.
    static func forecastJSON(temperature: Double = 7.0, code: Int = 61, rain: [Int?] = [60, 55, 18, 0, 0, 0],
                             hourCodes: [Int]? = nil, high: Double = 7.2, low: Double = 0.4,
                             dayCount: Int = 7) -> Data {
        let hourStart = 1_796_724_000.0
        let times = rain.indices.map { hourStart + Double($0) * 3600 }
        let codes = hourCodes ?? rain.map { ($0 ?? 0) >= 50 ? 61 : 1 }
        let dayStart = 1_796_684_400.0   // 2026-12-08 00:00 Berlin
        let days = Array(0..<dayCount)
        let json: [String: Any] = [
            "timezone": "Europe/Berlin",
            "current": [
                "time": 1_796_725_800, "interval": 900, "temperature_2m": temperature, "apparent_temperature": 3.5,
                "relative_humidity_2m": 79, "weather_code": code, "is_day": 1, "wind_speed_10m": 14.3,
                "wind_direction_10m": 321, "uv_index": 1.0,
            ],
            "hourly": [
                "time": times, "temperature_2m": rain.map { _ in 7.1 }, "weather_code": codes,
                "precipitation_probability": rain.map { $0 as Any? ?? NSNull() }, "is_day": rain.map { _ in 1 },
            ],
            "daily": [
                "time": days.map { dayStart + Double($0) * 86400 },
                "temperature_2m_max": days.map { high + Double($0) },
                "temperature_2m_min": days.map { low - Double($0) },
                "weather_code": days.map { [61, 3, 0, 73, 2, 80, 1][$0 % 7] },
                "precipitation_probability_max": days.map { [100, 20, 0, 80, 5, 60, 10][$0 % 7] },
                "uv_index_max": days.map { _ in 1.05 },
                // Berlin in December: sunrise ~08:10, sunset ~15:53.
                "sunrise": days.map { dayStart + Double($0) * 86400 + 8 * 3600 + 600 },
                "sunset": days.map { dayStart + Double($0) * 86400 + 15 * 3600 + 53 * 60 },
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    static let geocodingJSON = Data(#"{"results":[{"id":2950159,"name":"Berlin","latitude":52.52437,"longitude":13.41053,"country":"Germany"}]}"#.utf8)
    static let noPlaceJSON = Data(#"{"generationtime_ms":0.1}"#.utf8)
}

final class FakeWeatherHTTP: WeatherHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URL] = []
    var forecast: Data = WeatherFixture.forecastJSON()
    var geocoding: Data = WeatherFixture.geocodingJSON
    var fails = false

    var requests: [URL] { lock.withLock { _requests } }
    var forecastCount: Int { requests.filter { $0.host == "api.open-meteo.com" }.count }
    var geocodingCount: Int { requests.filter { $0.host == "geocoding-api.open-meteo.com" }.count }

    func get(_ url: URL) async throws -> Data {
        lock.withLock { _requests.append(url) }
        if fails { throw WeatherError.server }
        return url.host == "geocoding-api.open-meteo.com" ? geocoding : forecast
    }
}

@MainActor
final class FakeWeatherLocator: WeatherLocating {
    var result: WeatherLocationResult = .located(WeatherFixture.berlin)
    var calls = 0
    var needsPermission = false
    func locate() async -> WeatherLocationResult {
        calls += 1
        return result
    }
}

@MainActor
final class FakeWeatherEvents: WeatherEvents {
    var tick: (@MainActor () -> Void)?
    var wake: (@MainActor () -> Void)?
    var interval: TimeInterval?
    var isRunning: Bool { tick != nil }

    func start(every interval: TimeInterval, tick: @escaping @MainActor () -> Void, wake: @escaping @MainActor () -> Void) {
        self.interval = interval
        self.tick = tick
        self.wake = wake
    }

    func stop() {
        tick = nil
        wake = nil
    }
}

@MainActor
final class FakeWeatherPlaceNamer: WeatherPlaceNaming {
    var name: String? = "Mitte"
    var calls = 0
    func placeName(at coordinate: WeatherCoordinate) async -> String? {
        calls += 1
        return name
    }
}
