import Foundation
import Testing
@testable import Overhead

struct OpenMeteoTests {
    @Test func theForecastURLAsksForEveryFieldTheModuleShows() throws {
        let url = OpenMeteo.forecastURL(WeatherFixture.berlin)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let value = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        for field in ["temperature_2m", "apparent_temperature", "relative_humidity_2m", "weather_code",
                      "wind_speed_10m", "wind_direction_10m", "uv_index"] {
            #expect(value("current").split(separator: ",").contains(Substring(field)))
        }
        #expect(!value("current").contains("pressure"))
        for field in ["temperature_2m_max", "temperature_2m_min", "weather_code", "precipitation_probability_max",
                      "sunrise", "sunset"] {
            #expect(value("daily").split(separator: ",").contains(Substring(field)))
        }
        #expect(value("forecast_days") == "10")
        #expect(value("hourly").contains("precipitation_probability"))
        #expect(value("timeformat") == "unixtime")
        #expect(value("timezone") == "auto")
        #expect(value("forecast_hours") == "48")
    }

    @Test func aForecastDecodesIntoAReport() throws {
        let report = try OpenMeteo.report(from: WeatherFixture.forecastJSON(), coordinate: WeatherFixture.berlin,
                                          placeName: nil, fetchedAt: WeatherFixture.start)
        #expect(report.timeZoneID == "Europe/Berlin")
        #expect(report.current.feelsLike == 3.5)
        #expect(report.current.windDirection == 321)
        #expect(report.hours.count == 6)
        #expect(report.hours.first?.rainChance == 60)
        #expect(report.today?.high == 7.2)
        #expect(report.today?.uvMax == 1.05)
        #expect(report.days.count == 7)
        #expect(report.days[1].high == 8.2)
        #expect(report.days[3].code == 73)
        #expect(report.days[3].rainChance == 80)
        #expect(report.today?.sunrise == Date(timeIntervalSince1970: 1_796_684_400 + 8 * 3600 + 600))
        #expect(report.locatedName == nil)
    }

    /// A live Open-Meteo answer for Berlin (units dropped), byte for byte: the daily
    /// block decodes into days, so an empty Days strip is not a decoding problem.
    @Test func aLiveResponseDecodesItsDays() throws {
        let live = Data(#"{"latitude":52.512604,"longitude":13.419517,"utc_offset_seconds":3600,"timezone":"Europe/Berlin","timezone_abbreviation":"GMT+1","current":{"time":1796729400,"interval":900,"temperature_2m":6.8,"apparent_temperature":3.2,"relative_humidity_2m":77,"weather_code":1,"is_day":1,"wind_speed_10m":13.7,"wind_direction_10m":315,"uv_index":1.05},"hourly":{"time":[1796727600,1796731200,1796734800],"temperature_2m":[6.7,6.9,7.1],"weather_code":[61,1,1],"precipitation_probability":[18,0,0],"is_day":[1,1,1]},"daily":{"time":[1796684400,1796770800],"temperature_2m_max":[7.1,7.1],"temperature_2m_min":[0.6,0.0],"weather_code":[61,80],"precipitation_probability_max":[100,100],"uv_index_max":[1.05,0.1],"sunrise":[1796713406,1796799873],"sunset":[1796741559,1796827943]}}"#.utf8)
        let report = try OpenMeteo.report(from: live, coordinate: WeatherFixture.berlin, placeName: nil, fetchedAt: WeatherFixture.start)
        #expect(report.days.count == 2)
        #expect(report.today?.rainChance == 100)
        #expect(report.today?.sunset == Date(timeIntervalSince1970: 1_796_741_559))
        #expect(report.hours.count == 3)
        #expect(report.format == WeatherReport.currentFormat)
    }

    @Test func missingHourlyRainChanceStaysNil() throws {
        let report = try OpenMeteo.report(from: WeatherFixture.forecastJSON(rain: [nil, 10]), coordinate: WeatherFixture.berlin,
                                          placeName: nil, fetchedAt: WeatherFixture.start)
        #expect(report.hours.map(\.rainChance) == [nil, 10])
    }

    @Test func garbageIsBadData() {
        #expect(throws: WeatherError.badData) {
            try OpenMeteo.report(from: Data("nope".utf8), coordinate: WeatherFixture.berlin, placeName: nil, fetchedAt: .now)
        }
    }

    @Test func geocodingFindsThePlaceOrSaysItIsNotFound() throws {
        #expect(try OpenMeteo.place(from: WeatherFixture.geocodingJSON).name == "Berlin")
        #expect(throws: WeatherError.placeNotFound) { try OpenMeteo.place(from: WeatherFixture.noPlaceJSON) }
    }

    @Test func aMissingUVIndexIsNotZero() throws {
        var json = try #require(JSONSerialization.jsonObject(with: WeatherFixture.forecastJSON()) as? [String: Any])
        var current = try #require(json["current"] as? [String: Any])
        current["uv_index"] = NSNull()
        json["current"] = current
        let report = try OpenMeteo.report(from: JSONSerialization.data(withJSONObject: json), coordinate: WeatherFixture.berlin,
                                          placeName: nil, fetchedAt: WeatherFixture.start)
        #expect(report.current.uvIndex == nil)
        #expect(WeatherFormat.uv(nil) == "--")
    }

    @Test func afterMidnightHighAndLowAreTheNewDays() throws {
        let report = try OpenMeteo.report(from: WeatherFixture.forecastJSON(), coordinate: WeatherFixture.berlin,
                                          placeName: nil, fetchedAt: WeatherFixture.start)
        #expect(WeatherFormat.today(report, now: WeatherFixture.start)?.high == 7.2)
        #expect(WeatherFormat.today(report, now: WeatherFixture.start.addingTimeInterval(86_400))?.high == 8.2)
        #expect(WeatherFormat.today(report, now: WeatherFixture.start.addingTimeInterval(30 * 86_400)) == nil)
    }
}

struct WeatherFormatTests {
    private let metric = WeatherFormat(usesFahrenheit: false)
    private let us = WeatherFormat(usesFahrenheit: true)
    private let en = Locale(identifier: "en_GB")

    @Test func unitsFollowTheMeasurementSystem() {
        #expect(WeatherFormat(locale: Locale(identifier: "en_US")).usesFahrenheit)
        #expect(!WeatherFormat(locale: Locale(identifier: "ru_RU")).usesFahrenheit)
        #expect(metric.temperature(7.04) == "7°")
        #expect(metric.temperature(-0.3) == "0°")
        #expect(metric.temperature(-6.7) == "-7°")
        #expect(us.temperature(0) == "32°")
        #expect(metric.wind(14.3) == "14 km/h")
        #expect(us.wind(16.09) == "10 mph")
    }

    @Test func compassAndUV() {
        #expect(WeatherFormat.compass(0) == "N")
        #expect(WeatherFormat.compass(321) == "NW")
        #expect(WeatherFormat.compass(359) == "N")
        #expect(WeatherFormat.compass(100) == "E")
        #expect(WeatherFormat.uv(1.0) == "1 Low")
        #expect(WeatherFormat.uv(7.4) == "7 High")
        #expect(WeatherFormat.uv(11) == "11 Extreme")
    }

    @Test func conditionsMapToNamesAndSymbols() {
        #expect(WeatherCondition(code: 0).symbol(isDay: true) == "sun.max.fill")
        #expect(WeatherCondition(code: 0).symbol(isDay: false) == "moon.stars.fill")
        #expect(WeatherCondition(code: 61).name == "Rain")
        #expect(WeatherCondition(code: 61).isWet)
        #expect(!WeatherCondition(code: 3).isWet)
        #expect(WeatherCondition(code: 73).isSnow)
        #expect(WeatherCondition(code: 42) == .unknown)
    }

    @Test func theCurrentHourReadsNow() {
        let tz = TimeZone(identifier: "Europe/Berlin")!
        let hour = Date(timeIntervalSince1970: 1_796_724_000)
        #expect(WeatherFormat.hourLabel(hour, now: WeatherFixture.start, timeZone: tz, locale: en) == "Now")
        #expect(WeatherFormat.hourLabel(hour.addingTimeInterval(7200), now: WeatherFixture.start, timeZone: tz, locale: en) == "13")
    }

    private func report(code: Int = 61, rain: [Int?], hourCodes: [Int]? = nil) throws -> WeatherReport {
        try OpenMeteo.report(from: WeatherFixture.forecastJSON(code: code, rain: rain, hourCodes: hourCodes),
                             coordinate: WeatherFixture.berlin, placeName: nil, fetchedAt: WeatherFixture.start)
    }

    @Test func summarySaysWhenRainStops() throws {
        // Hours from 11:00 Berlin; rain at 11 and 12, dry from 13.
        let line = metric.daySummary(try report(rain: [60, 55, 18, 0]), now: WeatherFixture.start, locale: en)
        #expect(line == "Rain until 13:00. High 7°, low 0°.")
    }

    @Test func summarySaysWhenRainStarts() throws {
        let line = metric.daySummary(try report(code: 2, rain: [0, 0, 10, 70, 80]), now: WeatherFixture.start, locale: en)
        #expect(line == "Rain likely from 14:00 (70%). High 7°, low 0°.")
    }

    @Test func summarySaysSnowForSnow() throws {
        let line = metric.daySummary(try report(code: 73, rain: [80, 80, 80], hourCodes: [73, 73, 73]),
                                     now: WeatherFixture.start, locale: en)
        #expect(line == "Snow for the next hours. High 7°, low 0°.")
    }

    @Test func aDryOutlookNamesTheCommonestComingCondition() throws {
        let dry = try report(code: 2, rain: [0, 0, 0, 0], hourCodes: [2, 3, 3, 1])
        #expect(metric.daySummary(dry, now: WeatherFixture.start, locale: en) == "Cloudy. High 7°, low 0°.")
    }
}

extension WeatherFormatTests {
    @Test func theWidgetLineLeavesOutTheRange() throws {
        let report = try OpenMeteo.report(from: WeatherFixture.forecastJSON(rain: [60, 55, 18, 0]),
                                          coordinate: WeatherFixture.berlin, placeName: nil, fetchedAt: WeatherFixture.start)
        #expect(WeatherFormat(usesFahrenheit: false).daySummary(report, now: WeatherFixture.start, includesRange: false,
                                                                locale: Locale(identifier: "en_GB")) == "Rain until 13:00.")
    }
}

extension WeatherFormatTests {
    @Test func anOldReportsCurrentRainDoesNotCount() throws {
        let report = try OpenMeteo.report(from: WeatherFixture.forecastJSON(rain: [60, 55, 0, 0, 0]),
                                          coordinate: WeatherFixture.berlin, placeName: nil, fetchedAt: WeatherFixture.start)
        let later = WeatherFixture.start.addingTimeInterval(3 * 3600)
        #expect(WeatherFormat(usesFahrenheit: false).daySummary(report, now: later, includesRange: false,
                                                                locale: Locale(identifier: "en_GB")) == "Mostly clear.")
    }
}

extension WeatherFormatTests {
    private var berlin: TimeZone { TimeZone(identifier: "Europe/Berlin")! }

    @Test func theDayStripSaysTodayThenTheWeekday() {
        let today = Date(timeIntervalSince1970: 1_796_684_400)   // Tue 2026-12-08 00:00 Berlin
        let en = Locale(identifier: "en_GB")
        #expect(WeatherFormat.dayLabel(today, now: WeatherFixture.start, timeZone: berlin, locale: en) == "Today")
        #expect(WeatherFormat.dayLabel(today.addingTimeInterval(86400), now: WeatherFixture.start, timeZone: berlin, locale: en) == "Wed")
        #expect(WeatherFormat.dayLabel(today.addingTimeInterval(5 * 86400), now: WeatherFixture.start, timeZone: berlin, locale: en) == "Sun")
    }

    private func report() throws -> WeatherReport {
        try OpenMeteo.report(from: WeatherFixture.forecastJSON(), coordinate: WeatherFixture.berlin, placeName: nil,
                             fetchedAt: WeatherFixture.start)
    }

    @Test func theNextSunEventsComeInOrder() throws {
        let report = try report()
        // 12:10: today's sunset, then tomorrow's sunrise.
        let midday = WeatherFormat.sunEvents(report, now: WeatherFixture.start)
        #expect(midday.map(\.kind) == [.sunset, .sunrise])
        #expect(midday.map { WeatherFormat.hour($0.time, timeZone: berlin, locale: Locale(identifier: "en_GB")) } == ["15:53", "8:10"])
        // 06:00: today's sunrise, then today's sunset.
        let early = WeatherFormat.sunEvents(report, now: WeatherFixture.start.addingTimeInterval(-(6 * 3600 + 600)))
        #expect(early.map(\.kind) == [.sunrise, .sunset])
        #expect(early.first?.time == report.days[0].sunrise)
    }

    @Test func theDayStripStartsToday() throws {
        let report = try report()
        let tomorrow = WeatherFixture.start.addingTimeInterval(86400)
        #expect(WeatherFormat.upcomingDays(report, now: WeatherFixture.start).count == 7)
        #expect(WeatherFormat.upcomingDays(report, now: tomorrow).first?.date == report.days[1].date)
    }

    @Test func aReportFromBeforeTheDaysStillDecodes() throws {
        // Saved reports had `today` and no `days`: they decode to no days, not a failure.
        let old = Data(#"{"coordinate":{"latitude":52.52,"longitude":13.41},"fetchedAt":0,"timeZoneID":"Europe/Berlin","current":{"temperature":1,"feelsLike":0,"code":3,"isDay":true,"humidity":80,"windSpeed":10,"windDirection":180,"pressure":1003,"uvIndex":0},"hours":[],"today":{"high":2,"low":-1,"code":3}}"#.utf8)
        let report = try JSONDecoder().decode(WeatherReport.self, from: old)
        #expect(report.days.isEmpty)
        #expect(report.current.code == 3)
    }
}

extension WeatherFormatTests {
    @Test func tomorrowInOneLine() throws {
        let report = try OpenMeteo.report(from: WeatherFixture.forecastJSON(), coordinate: WeatherFixture.berlin,
                                          placeName: nil, fetchedAt: WeatherFixture.start)
        // Day 1 of the fixture: cloudy, 8.2 / -0.6, 20%.
        #expect(WeatherFormat(usesFahrenheit: false).tomorrow(report, now: WeatherFixture.start) == "Tomorrow: Cloudy, 8° / -1°")
        let lastDay = WeatherFixture.start.addingTimeInterval(6 * 86400)
        #expect(WeatherFormat(usesFahrenheit: false).tomorrow(report, now: lastDay) == nil)
    }
}
