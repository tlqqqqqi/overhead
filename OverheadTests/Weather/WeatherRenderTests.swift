import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// The Weather tab and Home widget in each state at their real sizes; PNGs go to
/// `OVERHEAD_RENDER_DIR` when set (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` on xcodebuild).
@MainActor
struct WeatherRenderTests {
    /// Home's body less the camera strip, the 8 pt gap and the 16 pt bottom padding.
    static let widgetHeight = HomeLayout.bodyHeight - 32 - 8 - 16
    /// The section body less the camera strip, the gap, the bottom padding and the sides.
    static let tabSize = CGSize(width: WeatherModule.sectionSize.width - 2 * HomeLayout.sidePadding,
                                height: WeatherModule.sectionSize.height - 32 - 8 - 16)

    private func module(city: String? = nil, locator: WeatherLocationResult = .located(WeatherFixture.berlin),
                        forecast: Data = WeatherFixture.forecastJSON(), fails: Bool = false,
                        age: TimeInterval = 0, placeName: String? = "Mitte",
                        strip: WeatherStrip = .hours, hoursLater: Double = 0) async -> WeatherModule {
        let http = FakeWeatherHTTP()
        http.forecast = forecast
        http.fails = fails
        let fake = FakeWeatherLocator()
        fake.result = locator
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        if let city { settings.set(WeatherModule.cityKey, .string(city)) }
        var now = WeatherFixture.start.addingTimeInterval(hoursLater * 3600)
        let namer = FakeWeatherPlaceNamer()
        namer.name = placeName
        let module = WeatherModule(http: http, locator: fake, namer: namer, events: FakeWeatherEvents(),
                                   defaults: UserDefaults(suiteName: "weather-render-\(UUID().uuidString)")!,
                                   wallClock: { now })
        module.attach(ModuleContext(now: { 0 }, settings: settings, changed: {}, peek: { _ in },
                                    showSection: { _ in }, holdOpen: { _, _ in }))
        module.setStrip(strip)
        module.usageChanged(true)
        await module.settle()
        if age > 0 {
            now = now.addingTimeInterval(age)
            http.fails = true
            module.retry()
            await module.settle()
        }
        return module
    }

    private func render(_ module: WeatherModule, _ name: String) throws {
        try CalendarRenderOutput.render(WeatherWidgetView(module: module), width: WeatherModule.widgetWidth,
                                        height: Self.widgetHeight, name: "weather-widget-\(name)")
        try CalendarRenderOutput.render(WeatherSectionView(module: module).environment(\.staticListRender, true), width: Self.tabSize.width,
                                        height: Self.tabSize.height, name: "weather-tab-\(name)")
    }

    @Test func everyStateRendersAtItsSize() async throws {
        try render(await module(), "1-rain-stopping.png")
        let clear = WeatherFixture.forecastJSON(temperature: 21.4, code: 0, rain: [0, 0, 10, 20, 40, 70, 80, 30, 0, 0, 0, 0],
                                                hourCodes: [0, 0, 1, 2, 3, 61, 63, 80, 2, 1, 0, 0], high: 24, low: 13)
        try render(await module(city: "Berlin", forecast: clear), "2-city-clear-then-rain.png")
        try render(await module(locator: .denied), "3-location-off.png")
        try render(await module(fails: true), "4-failed.png")
        try render(await module(age: 3 * 3600), "5-stale.png")
        try render(await module(strip: .days), "6-days.png")
        try render(await module(forecast: clear, placeName: nil, strip: .days, hoursLater: -6), "7-unnamed-morning-days.png")
        let snow = WeatherFixture.forecastJSON(temperature: -0.4, code: 73, rain: [80, 93, 98, 100, 100, 100, 98, 98, 95, 90, 83, 68],
                                               hourCodes: Array(repeating: 73, count: 12), high: 0, low: -2)
        try render(await module(forecast: snow, placeName: "Sankt Petersburg"), "8-snow-long-name.png")
        let longHours = WeatherFixture.forecastJSON(code: 73, rain: (0..<48).map { [80, 30, 0, 10][$0 % 4] },
                                                    hourCodes: (0..<48).map { [73, 3, 2, 1][$0 % 4] }, high: 0, low: -2)
        try render(await module(forecast: longHours, placeName: "Greenfield Valley Municipal District of the Northern Lakes Region"), "9-48-hours-very-long-name.png")
        try render(await module(forecast: WeatherFixture.forecastJSON(dayCount: 0), strip: .days), "10-days-empty.png")
        try render(await module(forecast: snow, placeName: "Sankt Petersburg", strip: .days), "11-snow-days.png")
    }
}
