import Foundation

/// A place to ask the weather for.
struct WeatherCoordinate: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double

    /// Great-circle distance in kilometres (haversine), enough to tell "moved" from "jitter".
    func kilometres(to other: WeatherCoordinate) -> Double {
        let r = 6371.0
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }
}

/// One fetched forecast: what the tab and the widget show. Metric throughout (°C, km/h);
/// `WeatherFormat` converts for display.
struct WeatherReport: Codable, Equatable, Sendable {
    struct Current: Codable, Equatable, Sendable {
        var temperature: Double
        var feelsLike: Double
        var code: Int
        var isDay: Bool
        var humidity: Double
        var windSpeed: Double
        /// Degrees the wind comes from (0 north, 90 east).
        var windDirection: Double
        /// Nil when the model gives none.
        var uvIndex: Double?
    }

    struct Hour: Codable, Equatable, Sendable {
        var time: Date
        var temperature: Double
        var code: Int
        var isDay: Bool
        /// 0...100; nil when the model gives none for that hour.
        var rainChance: Int?
    }

    struct Day: Codable, Equatable, Sendable {
        /// The day's local midnight.
        var date: Date
        var high: Double
        var low: Double
        var code: Int
        var rainChance: Int?
        var uvMax: Double?
        /// Nil in polar day or night.
        var sunrise: Date?
        var sunset: Date?
    }

    /// What this version of the app fetches: 1 had no days, 2 has them and
    /// 48 hours with 10 days. Bump it whenever the report gains data the tab shows.
    static let currentFormat = 3

    /// The format the report was fetched in; a saved one from before the mark reads as 1.
    var format: Int = WeatherReport.currentFormat
    /// The typed city's name ("Berlin"); nil for the Mac's own location.
    var placeName: String?
    /// The Mac's location named by reverse geocoding ("Mitte"); nil for a typed city or when
    /// no name was found.
    var locatedName: String?
    var coordinate: WeatherCoordinate
    var fetchedAt: Date
    /// The place's time zone, so hours read as local time there.
    var timeZoneID: String
    var current: Current
    var hours: [Hour]
    /// Today first, then the coming days (7 in all).
    var days: [Day]

    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
    /// The forecast's first day: today when the report is fresh.
    var today: Day? { days.first }
    /// What the place reads as: the typed city, else the Mac's location's name.
    var displayName: String? { placeName ?? locatedName }

    init(placeName: String?, locatedName: String? = nil, coordinate: WeatherCoordinate, fetchedAt: Date,
         timeZoneID: String, current: Current, hours: [Hour], days: [Day]) {
        self.placeName = placeName
        self.locatedName = locatedName
        self.coordinate = coordinate
        self.fetchedAt = fetchedAt
        self.timeZoneID = timeZoneID
        self.current = current
        self.hours = hours
        self.days = days
    }

    private enum CodingKeys: String, CodingKey {
        case format, placeName, locatedName, coordinate, fetchedAt, timeZoneID, current, hours, days
    }

    /// A report saved before the days decodes with none and format 1, so a relaunch
    /// still shows it until the refetch it triggers lands.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(Int.self, forKey: .format) ?? 1
        placeName = try c.decodeIfPresent(String.self, forKey: .placeName)
        locatedName = try c.decodeIfPresent(String.self, forKey: .locatedName)
        coordinate = try c.decode(WeatherCoordinate.self, forKey: .coordinate)
        fetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
        timeZoneID = try c.decode(String.self, forKey: .timeZoneID)
        current = try c.decode(Current.self, forKey: .current)
        hours = try c.decode([Hour].self, forKey: .hours)
        days = try c.decodeIfPresent([Day].self, forKey: .days) ?? []
    }
}

/// Which row the Weather tab's strip shows; remembered between opens.
enum WeatherStrip: String, CaseIterable {
    case hours, days
}

/// A sunrise or a sunset, for the tab's details.
struct WeatherSunEvent: Equatable {
    enum Kind: Equatable { case sunrise, sunset }
    var kind: Kind
    var time: Date
}

/// What a WMO weather code (Open-Meteo's `weather_code`) means: a name and an SF Symbol.
enum WeatherCondition: Equatable {
    case clear, mainlyClear, partlyCloudy, overcast, fog, drizzle, freezingDrizzle, rain,
         freezingRain, snow, snowGrains, showers, snowShowers, thunderstorm, hail, unknown

    init(code: Int) {
        switch code {
        case 0: self = .clear
        case 1: self = .mainlyClear
        case 2: self = .partlyCloudy
        case 3: self = .overcast
        case 45, 48: self = .fog
        case 51, 53, 55: self = .drizzle
        case 56, 57: self = .freezingDrizzle
        case 61, 63, 65: self = .rain
        case 66, 67: self = .freezingRain
        case 71, 73, 75: self = .snow
        case 77: self = .snowGrains
        case 80, 81, 82: self = .showers
        case 85, 86: self = .snowShowers
        case 95: self = .thunderstorm
        case 96, 99: self = .hail
        default: self = .unknown
        }
    }

    var name: String {
        switch self {
        case .clear: "Clear"
        case .mainlyClear: "Mostly clear"
        case .partlyCloudy: "Partly cloudy"
        case .overcast: "Cloudy"
        case .fog: "Fog"
        case .drizzle: "Drizzle"
        case .freezingDrizzle: "Freezing drizzle"
        case .rain: "Rain"
        case .freezingRain: "Freezing rain"
        case .snow: "Snow"
        case .snowGrains: "Snow grains"
        case .showers: "Showers"
        case .snowShowers: "Snow showers"
        case .thunderstorm: "Thunderstorm"
        case .hail: "Thunderstorm with hail"
        case .unknown: "Unknown"
        }
    }

    /// Something falls from the sky.
    var isWet: Bool {
        switch self {
        case .drizzle, .freezingDrizzle, .rain, .freezingRain, .snow, .snowGrains, .showers,
             .snowShowers, .thunderstorm, .hail: true
        default: false
        }
    }

    var isSnow: Bool { [.snow, .snowGrains, .snowShowers].contains(self) }

    /// The `.fill` symbol, so `.multicolor` gives sun yellow and drops blue.
    func symbol(isDay: Bool) -> String {
        switch self {
        case .clear: isDay ? "sun.max.fill" : "moon.stars.fill"
        case .mainlyClear, .partlyCloudy: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .overcast: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .drizzle, .freezingDrizzle: "cloud.drizzle.fill"
        case .rain, .freezingRain: "cloud.rain.fill"
        case .showers: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case .snow, .snowGrains, .snowShowers: "cloud.snow.fill"
        case .thunderstorm: "cloud.bolt.rain.fill"
        case .hail: "cloud.hail.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

/// Display text for weather values, by the locale's measurement system: metric shows °C and
/// km/h; US shows °F and mph. Pure, so tests pin the locale.
struct WeatherFormat {
    var usesFahrenheit: Bool

    init(locale: Locale = .current) {
        usesFahrenheit = locale.measurementSystem == .us
    }

    init(usesFahrenheit: Bool) { self.usesFahrenheit = usesFahrenheit }

    /// "7°", "-3°": whole degrees, never "-0°".
    func temperature(_ celsius: Double) -> String {
        let value = usesFahrenheit ? celsius * 9 / 5 + 32 : celsius
        let rounded = Int(value.rounded())
        return "\(rounded)°"
    }

    func wind(_ kmh: Double) -> String {
        usesFahrenheit ? "\(Int((kmh / 1.609344).rounded())) mph" : "\(Int(kmh.rounded())) km/h"
    }

    /// "N", "NE" ... where the wind comes from.
    static func compass(_ degrees: Double) -> String {
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int(((degrees.truncatingRemainder(dividingBy: 360) + 360 + 22.5) / 45).rounded(.down)) % 8
        return points[index]
    }

    /// The UV index with its WHO band: "2 Low", "7 High".
    static func uv(_ index: Double?) -> String {
        guard let index else { return "--" }
        let value = Int(index.rounded())
        let band = switch value {
        case ..<3: "Low"
        case 3..<6: "Moderate"
        case 6..<8: "High"
        case 8..<11: "Very high"
        default: "Extreme"
        }
        return "\(value) \(band)"
    }

    /// "14:00" in the place's time zone, in the locale's hour style.
    static func hour(_ date: Date, timeZone: TimeZone, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// The hourly strip's label: "Now" for the current hour, else the hour alone ("14", "2 PM").
    static func hourLabel(_ date: Date, now: Date, timeZone: TimeZone, locale: Locale = .current) -> String {
        if date <= now { return "Now" }
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone).hour()
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// The day strip's label: "Today" for the place's current day, else the short weekday
    /// ("Wed").
    static func dayLabel(_ date: Date, now: Date, timeZone: TimeZone, locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone).weekday(.abbreviated)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// The days from the place's today on.
    static func upcomingDays(_ report: WeatherReport, now: Date) -> [WeatherReport.Day] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = report.timeZone
        let today = calendar.startOfDay(for: now)
        return report.days.filter { $0.date >= today.addingTimeInterval(-3600) }
    }

    /// The place's day now: after midnight the forecast's second day; nil when it has none.
    static func today(_ report: WeatherReport, now: Date) -> WeatherReport.Day? {
        upcomingDays(report, now: now).first
    }

    /// The next two sunrises and sunsets from now, in order: after midday, today's sunset and
    /// tomorrow's sunrise.
    static func sunEvents(_ report: WeatherReport, now: Date) -> [WeatherSunEvent] {
        let all = report.days.flatMap { day in
            [day.sunrise.map { WeatherSunEvent(kind: .sunrise, time: $0) },
             day.sunset.map { WeatherSunEvent(kind: .sunset, time: $0) }].compactMap { $0 }
        }
        return Array(all.filter { $0.time > now }.sorted { $0.time < $1.time }.prefix(2))
    }

    /// "Tomorrow: Cloudy, 8° / -1°", or nil when the report has no next day.
    func tomorrow(_ report: WeatherReport, now: Date) -> String? {
        let days = Self.upcomingDays(report, now: now)
        guard days.count > 1 else { return nil }
        let day = days[1]
        return "Tomorrow: \(WeatherCondition(code: day.code).name), \(temperature(day.high)) / \(temperature(day.low))"
    }

    /// One line for the day: what the next hours bring, then the high and low.
    /// "Rain until 14:00. High 7°, low 0°." / "Rain likely from 16:00 (70%). ..." /
    /// "Partly cloudy. ..."
    func daySummary(_ report: WeatherReport, now: Date, includesRange: Bool = true, locale: Locale = .current) -> String {
        let hours = report.hours.filter { $0.time > now.addingTimeInterval(-3600) }
        let tz = report.timeZone
        func wet(_ hour: WeatherReport.Hour) -> Bool {
            (hour.rainChance ?? 0) >= 50 || WeatherCondition(code: hour.code).isWet && (hour.rainChance ?? 100) >= 30
        }
        func noun(_ hours: [WeatherReport.Hour]) -> String {
            hours.contains { WeatherCondition(code: $0.code).isSnow } ? "Snow" : "Rain"
        }
        // An old report's "current" is history: then only the hours count.
        let currentWet = now.timeIntervalSince(report.fetchedAt) < 3600 && WeatherCondition(code: report.current.code).isWet
        let nowWet = currentWet || hours.first.map(wet) == true
        var lead: String
        if nowWet {
            if let dry = hours.dropFirst().first(where: { !wet($0) }) {
                let wetHours = Array(hours.prefix { wet($0) })
                lead = "\(noun(wetHours.isEmpty ? Array(hours.prefix(1)) : wetHours)) until \(Self.hour(dry.time, timeZone: tz, locale: locale))"
            } else {
                lead = "\(noun(hours)) for the next hours"
            }
        } else if let start = hours.first(where: wet) {
            lead = "\(noun([start])) likely from \(Self.hour(start.time, timeZone: tz, locale: locale))"
            if let chance = start.rainChance { lead += " (\(chance)%)" }
        } else {
            // Dry ahead: the commonest condition of the coming hours (the earliest on a tie).
            let codes = hours.map(\.code)
            let common = codes.max { a, b in
                let (ca, cb) = (codes.filter { $0 == a }.count, codes.filter { $0 == b }.count)
                return ca != cb ? ca < cb : codes.firstIndex(of: a)! > codes.firstIndex(of: b)!
            }
            lead = WeatherCondition(code: common ?? report.current.code).name
        }
        guard includesRange, let today = Self.today(report, now: now) else { return lead + "." }
        return "\(lead). High \(temperature(today.high)), low \(temperature(today.low))."
    }
}
