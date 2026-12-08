import Foundation

/// GET a URL and return its body; URLSession in the app, a fake in tests.
protocol WeatherHTTP: Sendable {
    func get(_ url: URL) async throws -> Data
}

struct URLSessionWeatherHTTP: WeatherHTTP {
    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Overhead", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw WeatherError.server
        }
        return data
    }
}

enum WeatherError: Error, Equatable {
    case server
    case badData
    case placeNotFound
}

/// A typed city, resolved by the geocoding API.
struct WeatherPlace: Codable, Equatable, Sendable {
    var name: String
    var coordinate: WeatherCoordinate
}

/// Open-Meteo, free and keyless: one forecast request gives current
/// conditions, the next hours and the coming days; the geocoding API resolves a typed city.
enum OpenMeteo {
    /// Two days of hours and ten days, both scrolled in the tab.
    static let hourCount = 48
    static let dayCount = 10

    static func forecastURL(_ c: WeatherCoordinate) -> URL {
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", c.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,is_day,wind_speed_10m,wind_direction_10m,uv_index"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max,uv_index_max,sunrise,sunset"),
            URLQueryItem(name: "forecast_hours", value: String(hourCount)),
            URLQueryItem(name: "forecast_days", value: String(dayCount)),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
        ]
        return parts.url!
    }

    static func geocodingURL(_ city: String) -> URL {
        var parts = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        parts.queryItems = [
            URLQueryItem(name: "name", value: city),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json"),
        ]
        return parts.url!
    }

    // MARK: Decoding

    private struct Forecast: Decodable {
        struct Current: Decodable {
            var temperature_2m: Double
            var apparent_temperature: Double
            var relative_humidity_2m: Double
            var weather_code: Int
            var is_day: Int
            var wind_speed_10m: Double
            var wind_direction_10m: Double
            var uv_index: Double?
        }
        struct Hourly: Decodable {
            var time: [Double]
            var temperature_2m: [Double?]
            var weather_code: [Int?]
            var precipitation_probability: [Int?]?
            var is_day: [Int?]?
        }
        struct Daily: Decodable {
            var time: [Double]
            var temperature_2m_max: [Double?]
            var temperature_2m_min: [Double?]
            var weather_code: [Int?]
            var precipitation_probability_max: [Int?]?
            var uv_index_max: [Double?]?
            var sunrise: [Double?]?
            var sunset: [Double?]?
        }
        var timezone: String
        var current: Current
        var hourly: Hourly?
        var daily: Daily?
    }

    static func report(from data: Data, coordinate: WeatherCoordinate, placeName: String?, fetchedAt: Date) throws -> WeatherReport {
        let f: Forecast
        do { f = try JSONDecoder().decode(Forecast.self, from: data) } catch { throw WeatherError.badData }
        let c = f.current
        var hours: [WeatherReport.Hour] = []
        if let h = f.hourly {
            for (i, t) in h.time.enumerated() {
                guard i < h.temperature_2m.count, i < h.weather_code.count,
                      let temp = h.temperature_2m[i], let code = h.weather_code[i] else { continue }
                let rain = h.precipitation_probability.flatMap { i < $0.count ? $0[i] : nil }
                let day = h.is_day.flatMap { i < $0.count ? $0[i] : nil } ?? 1
                hours.append(.init(time: Date(timeIntervalSince1970: t), temperature: temp, code: code,
                                   isDay: day != 0, rainChance: rain))
            }
        }
        var days: [WeatherReport.Day] = []
        if let d = f.daily {
            func at<T>(_ values: [T?]?, _ i: Int) -> T? { values.flatMap { i < $0.count ? $0[i] : nil } }
            for (i, t) in d.time.enumerated() {
                guard let high = at(d.temperature_2m_max, i), let low = at(d.temperature_2m_min, i),
                      let code = at(d.weather_code, i) else { continue }
                days.append(.init(date: Date(timeIntervalSince1970: t), high: high, low: low, code: code,
                                  rainChance: at(d.precipitation_probability_max, i), uvMax: at(d.uv_index_max, i),
                                  sunrise: at(d.sunrise, i).map(Date.init(timeIntervalSince1970:)),
                                  sunset: at(d.sunset, i).map(Date.init(timeIntervalSince1970:))))
            }
        }
        return WeatherReport(
            placeName: placeName, coordinate: coordinate, fetchedAt: fetchedAt, timeZoneID: f.timezone,
            current: .init(temperature: c.temperature_2m, feelsLike: c.apparent_temperature, code: c.weather_code,
                           isDay: c.is_day != 0, humidity: c.relative_humidity_2m, windSpeed: c.wind_speed_10m,
                           windDirection: c.wind_direction_10m, uvIndex: c.uv_index ?? 0),
            hours: hours, days: days
        )
    }

    private struct Geocoding: Decodable {
        struct Result: Decodable {
            var name: String
            var latitude: Double
            var longitude: Double
        }
        var results: [Result]?
    }

    static func place(from data: Data) throws -> WeatherPlace {
        let g: Geocoding
        do { g = try JSONDecoder().decode(Geocoding.self, from: data) } catch { throw WeatherError.badData }
        guard let r = g.results?.first else { throw WeatherError.placeNotFound }
        return WeatherPlace(name: r.name, coordinate: .init(latitude: r.latitude, longitude: r.longitude))
    }

    static func fetchReport(_ http: WeatherHTTP, at coordinate: WeatherCoordinate, placeName: String?, now: Date) async throws -> WeatherReport {
        try report(from: try await http.get(forecastURL(coordinate)), coordinate: coordinate, placeName: placeName, fetchedAt: now)
    }

    static func findPlace(_ http: WeatherHTTP, city: String) async throws -> WeatherPlace {
        try place(from: try await http.get(geocodingURL(city)))
    }
}
