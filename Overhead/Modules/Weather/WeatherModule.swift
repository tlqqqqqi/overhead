import AppKit
import Foundation
import Observation
import SwiftUI

/// The beats the module refreshes on: a slow repeating check and the Mac waking. The system's
/// timer and NSWorkspace in the app, a fake in tests.
@MainActor
protocol WeatherEvents: AnyObject {
    func start(every interval: TimeInterval, tick: @escaping @MainActor () -> Void, wake: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor
final class SystemWeatherEvents: WeatherEvents {
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?

    func start(every interval: TimeInterval, tick: @escaping @MainActor () -> Void, wake: @escaping @MainActor () -> Void) {
        stop()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { wake() } }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }
}

/// Weather in the notch: current conditions, the next hours or the
/// coming days with their rain chance, a one-line day summary and the next sunrise and sunset,
/// in its own tab and as a Home widget. The Mac's location is named by reverse geocoding. Open-Meteo data
/// for the Mac's location, or a city typed in Settings, which also
/// stands in when location access is off. Refreshes every 20 minutes while in use, on wake and
/// when the place changes; the last report is kept for a relaunch.
@MainActor
@Observable
final class WeatherModule: NotchModule {
    let id = "weather"
    static let sectionID = SectionID("weather")
    nonisolated static let hue = Color.blue

    enum Status: Equatable {
        case idle
        case loading
        /// No city typed and location access is off: nothing to ask the weather for.
        case needsPlace
        /// The typed city was not found.
        case cityNotFound
        case failed
    }

    private(set) var report: WeatherReport?
    private(set) var status: Status = .idle
    /// Location access is off (the typed city, if any, is used instead).
    private(set) var locationDenied = false
    /// The city typed in Settings; empty uses the Mac's location.
    private(set) var city: String = ""
    /// Read when the report changes and on each beat, for "Now" and the stale mark.
    private(set) var now: Date
    /// The tab's strip: the next hours (default) or the coming days; remembered.
    private(set) var strip: WeatherStrip

    /// How often the weather is fetched while in use (Open-Meteo's current values move every
    /// 15 minutes).
    static let refreshInterval: TimeInterval = 20 * 60
    /// On wake the weather is fetched again when older than this.
    static let wakeMaxAge: TimeInterval = 5 * 60
    /// How often the slow beat checks whether a refresh is due.
    static let beat: TimeInterval = 5 * 60
    /// A move further than this counts as a new place.
    static let movedKilometres: Double = 3
    /// Older than this, the values dim and say when they were fetched.
    static let staleAge: TimeInterval = 60 * 60
    static let cityKey = "weather.city"

    @ObservationIgnored private let http: WeatherHTTP
    @ObservationIgnored private let locator: WeatherLocating
    @ObservationIgnored private let namer: WeatherPlaceNaming
    @ObservationIgnored private let events: WeatherEvents
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let wallClock: () -> Date
    @ObservationIgnored private var context: ModuleContext?
    @ObservationIgnored private var settingsObservation: SettingsObservation?
    @ObservationIgnored private var inUse = false
    /// Bumped when use stops or a newer refresh starts: older completions are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var resolvedCity: (query: String, place: WeatherPlace)?
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    private enum Keys {
        /// Session data: stays out of the settings document.
        static let report = "module.weather.report"
        static let place = "module.weather.place"
        static let strip = "module.weather.strip"
    }

    private struct SavedPlace: Codable {
        var query: String
        var place: WeatherPlace
    }

    convenience init() {
        self.init(http: URLSessionWeatherHTTP(), locator: CoreLocationWeatherLocator(), namer: MapKitWeatherPlaceNamer(),
                  events: SystemWeatherEvents(),
                  defaults: .standard, wallClock: Date.init)
    }

    init(http: WeatherHTTP, locator: WeatherLocating, namer: WeatherPlaceNaming, events: WeatherEvents,
         defaults: UserDefaults, wallClock: @escaping () -> Date) {
        self.http = http
        self.locator = locator
        self.namer = namer
        self.events = events
        self.defaults = defaults
        self.wallClock = wallClock
        now = wallClock()
        strip = defaults.string(forKey: Keys.strip).flatMap(WeatherStrip.init(rawValue:)) ?? .hours
        report = defaults.data(forKey: Keys.report).flatMap { try? JSONDecoder().decode(WeatherReport.self, from: $0) }
        if let saved = defaults.data(forKey: Keys.place).flatMap({ try? JSONDecoder().decode(SavedPlace.self, from: $0) }) {
            resolvedCity = (saved.query, saved.place)
        }
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        city = Self.normalised(context.settings.string(Self.cityKey))
        settingsObservation = context.settings.observe { [weak self] settings in
            guard let self else { return }
            let next = Self.normalised(settings.string(Self.cityKey))
            guard next != city else { return }
            city = next
            if inUse { startRefresh(maxAge: 0) }
        }
    }

    private static func normalised(_ city: String?) -> String {
        (city ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Settings: a typed city, or empty for the Mac's location.
    func setCity(_ value: String) {
        context?.settings.set(Self.cityKey, Self.normalised(value).isEmpty ? nil : .string(Self.normalised(value)))
    }

    /// The tab's Hours | Days switch.
    func setStrip(_ value: WeatherStrip) {
        strip = value
        defaults.set(value.rawValue, forKey: Keys.strip)
    }

    // MARK: Use

    func usageChanged(_ inUse: Bool) {
        guard inUse != self.inUse else { return }
        self.inUse = inUse
        if inUse {
            events.start(every: Self.beat, tick: { [weak self] in self?.tick() }, wake: { [weak self] in self?.didWake() })
            startRefresh(maxAge: Self.refreshInterval)
        } else {
            events.stop()
            generation += 1
            inFlight?.cancel()
            inFlight = nil
            if status == .loading { status = .idle }
        }
    }

    private func tick() {
        now = wallClock()
        guard inUse else { return }
        if age.map({ $0 >= Self.refreshInterval }) ?? true { startRefresh(maxAge: Self.refreshInterval) }
    }

    private func didWake() {
        now = wallClock()
        guard inUse else { return }
        startRefresh(maxAge: Self.wakeMaxAge)
    }

    /// The Retry button: fetch now.
    func retry() { startRefresh(maxAge: 0) }

    private var age: TimeInterval? { report.map { wallClock().timeIntervalSince($0.fetchedAt) } }

    var isStale: Bool { report.map { now.timeIntervalSince($0.fetchedAt) > Self.staleAge } ?? false }

    @discardableResult
    func startRefresh(maxAge: TimeInterval) -> Task<Void, Never> {
        let task = Task { await refresh(maxAge: maxAge) }
        inFlight = task
        return task
    }

    /// Waits for the refresh in flight, if any (tests).
    func settle() async { await inFlight?.value }

    /// Finds the place (typed city, else the Mac's location), then fetches unless the saved
    /// report is for the same place and younger than `maxAge`.
    func refresh(maxAge: TimeInterval) async {
        guard inUse else { return }
        generation += 1
        let mine = generation
        now = wallClock()
        if report == nil { status = .loading }

        let target: (coordinate: WeatherCoordinate, name: String?)
        if !city.isEmpty {
            do {
                let place = try await place(for: city)
                guard mine == generation else { return }
                target = (place.coordinate, place.name)
            } catch {
                guard mine == generation else { return }
                if (error as? WeatherError) == .placeNotFound {
                    // The report is for another place: never shown under a city not found.
                    report = nil
                    defaults.removeObject(forKey: Keys.report)
                    status = .cityNotFound
                } else {
                    status = .failed
                }
                return
            }
            // A typed city never asks for location access.
        } else {
            let found = await locator.locate()
            guard mine == generation else { return }
            switch found {
            case .located(let c):
                locationDenied = false
                target = (c, nil)
            case .denied:
                locationDenied = true
                status = .needsPlace
                return
            case .unavailable:
                // Keep showing the saved report; with none, say it failed.
                if let report, report.placeName == nil {
                    target = (report.coordinate, nil)
                } else {
                    status = .failed
                    return
                }
            }
        }

        let clock = wallClock()
        // A report in an older format lacks what this version shows: fetch it now.
        if let report, report.format >= WeatherReport.currentFormat, report.placeName == target.name,
           report.coordinate.kilometres(to: target.coordinate) < Self.movedKilometres,
           clock.timeIntervalSince(report.fetchedAt) < maxAge {
            status = .idle
            now = clock
            return
        }

        do {
            var fresh = try await OpenMeteo.fetchReport(http, at: target.coordinate, placeName: target.name, now: clock)
            guard mine == generation else { return }
            if target.name == nil { fresh.locatedName = await locatedName(for: target.coordinate) }
            guard mine == generation else { return }
            publish(fresh)
            status = .idle
            now = wallClock()
        } catch {
            guard mine == generation else { return }
            status = .failed
        }
    }

    private func publish(_ fresh: WeatherReport) {
        report = fresh
        if let data = try? JSONEncoder().encode(fresh) { defaults.set(data, forKey: Keys.report) }
        context?.changed()
    }

    /// The Mac's location's name: the last one while the Mac has not moved, else looked up.
    private func locatedName(for coordinate: WeatherCoordinate) async -> String? {
        if let report, report.placeName == nil, let name = report.locatedName,
           report.coordinate.kilometres(to: coordinate) < Self.movedKilometres { return name }
        return await namer.placeName(at: coordinate)
    }

    /// The typed city's coordinates, geocoded once per spelling and kept.
    private func place(for city: String) async throws -> WeatherPlace {
        if let resolvedCity, resolvedCity.query.caseInsensitiveCompare(city) == .orderedSame { return resolvedCity.place }
        let place = try await OpenMeteo.findPlace(http, city: city)
        resolvedCity = (city, place)
        if let data = try? JSONEncoder().encode(SavedPlace(query: city, place: place)) { defaults.set(data, forKey: Keys.place) }
        return place
    }

    /// A line for the settings page: where the weather comes from now.
    var sourceLine: String {
        if !city.isEmpty {
            if status == .cityNotFound { return "\"\(city)\" was not found." }
            return "Showing \(report?.placeName ?? city)."
        }
        if locationDenied { return "Location access is off: type a city." }
        if let name = report?.placeName == nil ? report?.locatedName : nil { return "Showing the Mac's location: \(name)." }
        return "Showing the Mac's location."
    }

    /// The day line without the high and low, for the tab's header and the widget,
    /// which show them elsewhere.
    var shortSummary: String? {
        report.map { WeatherFormat().daySummary($0, now: now, includesRange: false) }
    }

    /// The hours from the current one on.
    var upcomingHours: [WeatherReport.Hour] {
        guard let report else { return [] }
        return report.hours.filter { $0.time > now.addingTimeInterval(-3600) }
    }

    /// The days from the place's today on.
    var upcomingDays: [WeatherReport.Day] {
        report.map { WeatherFormat.upcomingDays($0, now: now) } ?? []
    }

    var tomorrowLine: String? {
        report.flatMap { WeatherFormat().tomorrow($0, now: now) }
    }

    /// The next sunrise and sunset.
    var sunEvents: [WeatherSunEvent] {
        report.map { WeatherFormat.sunEvents($0, now: now) } ?? []
    }

    // MARK: Panel

    /// Compact (was 640 x 290): the Shelf's width, the strip scrolls instead of growing.
    static let sectionSize = CGSize(width: 520, height: 240)
    static let widgetWidth: CGFloat = 230

    var section: ModuleSection? {
        ModuleSection(id: Self.sectionID, title: "Weather", symbol: "cloud.sun.fill", size: Self.sectionSize) { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(WeatherSectionView(module: self))
        }
    }

    var widgets: [ModuleWidget] {
        [ModuleWidget(id: "weather", title: "Weather", width: Self.widgetWidth) { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(WeatherWidgetView(module: self))
        }]
    }

    var settingsContent: AnyView? { AnyView(WeatherSettingsView(module: self)) }
}
