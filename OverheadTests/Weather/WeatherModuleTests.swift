import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
struct WeatherModuleTests {
    final class Clock { var now = WeatherFixture.start }

    struct Rig {
        let module: WeatherModule
        let http: FakeWeatherHTTP
        let locator: FakeWeatherLocator
        let namer: FakeWeatherPlaceNamer
        let events: FakeWeatherEvents
        let clock: Clock
        let settings: SettingsStore
        let defaults: UserDefaults
    }

    private func rig(defaults: UserDefaults? = nil, city: String? = nil) -> Rig {
        let defaults = defaults ?? UserDefaults(suiteName: "weather-tests-\(UUID().uuidString)")!
        let http = FakeWeatherHTTP()
        let locator = FakeWeatherLocator()
        let namer = FakeWeatherPlaceNamer()
        let events = FakeWeatherEvents()
        let clock = Clock()
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        if let city { settings.set(WeatherModule.cityKey, .string(city)) }
        let module = WeatherModule(http: http, locator: locator, namer: namer, events: events, defaults: defaults, wallClock: { clock.now })
        module.attach(ModuleContext(now: { 0 }, settings: settings, changed: {}, peek: { _ in },
                                    showSection: { _ in }, holdOpen: { _, _ in }))
        return Rig(module: module, http: http, locator: locator, namer: namer, events: events, clock: clock, settings: settings, defaults: defaults)
    }

    @Test func notInUseNothingIsLocatedOrFetched() async {
        let r = rig()
        r.module.usageChanged(false)
        await r.module.settle()
        #expect(r.locator.calls == 0)
        #expect(r.http.requests.isEmpty)
        #expect(!r.events.isRunning)
    }

    @Test func inUseFetchesTheMacsLocationAndStartsTheBeat() async throws {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        let report = try #require(r.module.report)
        #expect(report.current.temperature == 7.0)
        #expect(report.placeName == nil)
        #expect(r.module.status == .idle)
        #expect(r.events.isRunning)
        #expect(r.events.interval == WeatherModule.beat)
        let url = try #require(r.http.requests.first)
        #expect(url.query?.contains("latitude=52.5200") == true)
    }

    @Test func theBeatRefreshesOnlyOnceTheReportIsTwentyMinutesOld() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        r.clock.now += 10 * 60
        r.events.tick?()
        await r.module.settle()
        #expect(r.http.forecastCount == 1)
        r.clock.now += 10 * 60
        r.events.tick?()
        await r.module.settle()
        #expect(r.http.forecastCount == 2)
    }

    @Test func wakeRefreshesAfterFiveMinutesAndNotBefore() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        r.clock.now += 2 * 60
        r.events.wake?()
        await r.module.settle()
        #expect(r.http.forecastCount == 1)
        r.clock.now += 4 * 60
        r.events.wake?()
        await r.module.settle()
        #expect(r.http.forecastCount == 2)
    }

    @Test func movingFurtherThanThreeKilometresFetchesTheNewPlaceAtOnce() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        r.locator.result = .located(WeatherCoordinate(latitude: 52.60, longitude: 13.41))   // ~9 km north
        r.clock.now += 60
        r.events.wake?()
        await r.module.settle()
        #expect(r.http.forecastCount == 2)
        #expect(r.module.report?.coordinate.latitude == 52.60)
    }

    @Test func aTypedCityWinsAndIsGeocodedOnceWithoutAskingForLocation() async {
        let r = rig(city: "Berlin")
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.locator.calls == 0)
        #expect(r.module.report?.placeName == "Berlin")
        r.clock.now += 30 * 60
        r.events.tick?()
        await r.module.settle()
        #expect(r.http.geocodingCount == 1)
        #expect(r.http.forecastCount == 2)
    }

    @Test func changingTheCityInSettingsRefreshesAtOnce() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        r.module.setCity("  Berlin ")
        #expect(r.module.city == "Berlin")
        await r.module.settle()
        #expect(r.module.report?.placeName == "Berlin")
        #expect(r.http.forecastCount == 2)
    }

    @Test func deniedLocationWithoutACityAsksForOne() async {
        let r = rig()
        r.locator.result = .denied
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.module.status == .needsPlace)
        #expect(r.module.locationDenied)
        #expect(r.http.requests.isEmpty)
        #expect(r.module.sourceLine.contains("type a city"))
    }

    @Test func anUnknownCityIsSaid() async {
        let r = rig(city: "Nowhereville")
        r.http.geocoding = WeatherFixture.noPlaceJSON
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.module.status == .cityNotFound)
    }

    /// Audit: after a city that is not found, the previous city's weather stayed on screen.
    @Test func anUnknownCityDropsThePreviousCitysReport() async {
        let r = rig(city: "Berlin")
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.module.report != nil)
        r.http.geocoding = WeatherFixture.noPlaceJSON
        r.module.setCity("Nowhereville")
        await r.module.settle()
        await r.module.refresh(maxAge: 0)
        #expect(r.module.status == .cityNotFound)
        #expect(r.module.report == nil)
        // A relaunch does not bring the old city back either.
        let relaunched = rig(defaults: r.defaults, city: "Nowhereville")
        #expect(relaunched.module.report == nil)
    }

    @Test func aFailedFetchKeepsTheLastReportAndRetryFetches() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        r.http.fails = true
        r.module.retry()
        await r.module.settle()
        #expect(r.module.status == .failed)
        #expect(r.module.report != nil)
        r.http.fails = false
        r.module.retry()
        await r.module.settle()
        #expect(r.module.status == .idle)
    }

    @Test func theLastReportSurvivesARelaunchAndIsNotRefetchedWhileFresh() async {
        let first = rig()
        first.module.usageChanged(true)
        await first.module.settle()

        let second = rig(defaults: first.defaults)
        #expect(second.module.report?.current.temperature == 7.0)
        second.module.usageChanged(true)
        await second.module.settle()
        #expect(second.http.forecastCount == 0)
    }

    /// A report saved by an earlier version has no days and no format mark. It decodes, and it used
    /// to count as fresh for 20 minutes, so the tab showed no days, no tomorrow, no sunrise and
    /// no high / low. A report in an older format is fetched again at once.
    @Test func aSavedReportInAnOlderFormatIsRefetchedAtOnce() async throws {
        let defaults = UserDefaults(suiteName: "weather-tests-\(UUID().uuidString)")!
        let old = try OpenMeteo.report(from: WeatherFixture.forecastJSON(), coordinate: WeatherFixture.berlin,
                                       placeName: nil, fetchedAt: WeatherFixture.start.addingTimeInterval(-5 * 60))
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["days"] = nil
        json["format"] = nil
        json["locatedName"] = "Mitte"
        defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: "module.weather.report")

        let r = rig(defaults: defaults)
        #expect(r.module.report?.days.isEmpty == true)
        #expect(r.module.report?.format == 1)
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.http.forecastCount == 1)
        #expect(r.module.report?.days.count == 7)
        #expect(r.module.tomorrowLine != nil)
        #expect(!r.module.sunEvents.isEmpty)
    }

    @Test func stoppingUseStopsTheBeatAndDropsALateResult() async {
        let r = rig()
        r.module.usageChanged(true)
        r.module.usageChanged(false)
        await r.module.settle()
        #expect(!r.events.isRunning)
        #expect(r.module.report == nil)
    }

    @Test func offersATabAndAHomeWidget() {
        let r = rig()
        #expect(r.module.section?.id == WeatherModule.sectionID)
        #expect(r.module.widgets.map(\.id) == ["weather"])
        #expect(r.module.liveItems.isEmpty)
        #expect(ModuleAppearance.of("weather").name == "Weather")
    }
}

extension WeatherModuleTests {
    @Test func anOldReportIsStaleOnceARefreshFails() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(!r.module.isStale)
        r.clock.now += 2 * 3600
        r.http.fails = true
        r.module.retry()
        await r.module.settle()
        #expect(r.module.isStale)
    }
}

extension WeatherModuleTests {
    @Test func theMacsLocationIsNamedOnceAndAgainAfterAMove() async {
        let r = rig()
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.module.report?.locatedName == "Mitte")
        #expect(r.module.report?.displayName == "Mitte")
        #expect(r.module.sourceLine == "Showing the Mac's location: Mitte.")
        r.clock.now += 30 * 60
        r.events.tick?()
        await r.module.settle()
        #expect(r.http.forecastCount == 2)
        #expect(r.namer.calls == 1)
        r.namer.name = "Pankow"
        r.locator.result = .located(WeatherCoordinate(latitude: 52.60, longitude: 13.41))
        r.events.wake?()
        await r.module.settle()
        #expect(r.namer.calls == 2)
        #expect(r.module.report?.displayName == "Pankow")
    }

    @Test func noNameStillShowsTheWeather() async {
        let r = rig()
        r.namer.name = nil
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.module.report != nil)
        #expect(r.module.report?.displayName == nil)
        #expect(r.module.sourceLine == "Showing the Mac's location.")
    }

    @Test func aTypedCityIsNeverReverseGeocoded() async {
        let r = rig(city: "Berlin")
        r.module.usageChanged(true)
        await r.module.settle()
        #expect(r.namer.calls == 0)
        #expect(r.module.report?.displayName == "Berlin")
    }

    @Test func theStripShowsHoursFirstAndRemembersDays() {
        let r = rig()
        #expect(r.module.strip == .hours)
        r.module.setStrip(.days)
        #expect(r.module.strip == .days)
        let again = rig(defaults: r.defaults)
        #expect(again.module.strip == .days)
    }
}
