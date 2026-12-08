import SwiftUI

/// A condition symbol in its own colours (sun yellow, drops blue): the one place weather uses
/// colour, as Apple Weather and iStat do.
struct WeatherSymbol: View {
    let code: Int
    let isDay: Bool
    var size: CGFloat

    var body: some View {
        Image(systemName: WeatherCondition(code: code).symbol(isDay: isDay))
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size, weight: .medium))
            .accessibilityLabel(WeatherCondition(code: code).name)
    }
}

/// The empty, loading and error states shared by the tab and the widget.
private struct WeatherStateView: View {
    let module: WeatherModule
    var compact: Bool

    var body: some View {
        VStack(spacing: 6) {
            switch module.status {
            case .needsPlace:
                Image(systemName: "location.slash").foregroundStyle(.secondary)
                Text(compact ? "Type a city in Settings" : "Location access is off. Type a city in Settings, or allow Overhead in Location Services.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                if !compact { SettingsLinkButton(title: "Open Location Services", url: WeatherSettingsView.locationPane) }
            case .cityNotFound:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text("\"\(module.city)\" was not found").foregroundStyle(.secondary).lineLimit(1)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text("Weather is unavailable").foregroundStyle(.secondary)
                Button("Retry") { module.retry() }.buttonStyle(.plain).foregroundStyle(WeatherModule.hue)
            case .loading, .idle:
                Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).opacity(0.5)
                Text("Loading weather").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: compact ? 12 : 13))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SettingsLinkButton: View {
    let title: String
    let url: URL

    var body: some View {
        Button(title) { NSWorkspace.shared.open(url) }
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Palette.fill(WeatherModule.hue)))
            .foregroundStyle(WeatherModule.hue)
    }
}

/// "updated 2 h ago" in `micro`, shown when the values are stale.
private struct StaleMark: View {
    let report: WeatherReport
    let now: Date

    var body: some View {
        Text("updated \(Self.age(report.fetchedAt, now: now))")
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.tertiary)
    }

    /// "3 hr. ago", measured against the module's clock.
    static func age(_ fetched: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: fetched, relativeTo: now)
    }
}

// MARK: Tab

/// The Weather tab, compact: the place, the temperature, the condition and the day
/// in words on the left; the details, today's high and low, the next sunrise and sunset and
/// tomorrow in a three-column grid on the right; under them an Hours | Days switch beside a
/// strip that scrolls sideways through two days of hours or ten days.
struct WeatherSectionView: View {
    let module: WeatherModule
    private let format = WeatherFormat()

    var body: some View {
        if let report = module.report {
            content(report)
        } else {
            WeatherStateView(module: module, compact: false)
        }
    }

    private func content(_ report: WeatherReport) -> some View {
        let stale = module.isStale
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 16) {
                header(report, stale: stale)
                    .frame(maxWidth: .infinity, alignment: .leading)
                details(report).foregroundStyle(stale ? .tertiary : .primary)
            }
            HStack(spacing: 8) {
                WeatherStripSwitch(selection: module.strip) { module.setStrip($0) }
                switch module.strip {
                case .hours:
                    WeatherScrollStrip(empty: "No hourly forecast yet", isEmpty: module.upcomingHours.isEmpty) {
                        ForEach(module.upcomingHours, id: \.time) { hour in
                            HourCell(hour: hour, now: module.now, timeZone: report.timeZone, format: format)
                        }
                    }
                    .id(WeatherStrip.hours)
                case .days:
                    WeatherScrollStrip(empty: "No daily forecast yet", isEmpty: module.upcomingDays.isEmpty) {
                        ForEach(module.upcomingDays, id: \.date) { day in
                            DayCell(day: day, now: module.now, timeZone: report.timeZone, format: format)
                        }
                    }
                    .id(WeatherStrip.days)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The place (with the stale mark and Retry), the temperature beside its symbol, the
    /// condition, then the day in one line.
    private func header(_ report: WeatherReport, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PlaceLabel(report: report)
                if stale { StaleMark(report: report, now: module.now).fixedSize() }
                if module.status == .failed {
                    Button { module.retry() } label: {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.warning)
                    }
                    .buttonStyle(.plain).help("The last refresh failed. Retry").accessibilityLabel("Retry")
                }
            }
            HStack(alignment: .center, spacing: 8) {
                WeatherSymbol(code: report.current.code, isDay: report.current.isDay, size: 30)
                    .frame(width: 40)
                Text(format.temperature(report.current.temperature))
                    .font(.system(size: 36, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(stale ? .tertiary : .primary)
                    .contentTransition(.numericText())
                    .fixedSize()
            }
            Text(WeatherCondition(code: report.current.code).name)
                .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            if let summary = module.shortSummary {
                Text(summary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(stale ? .tertiary : .primary)
                    .lineLimit(1).truncationMode(.tail)
                    .help(summary)
            }
        }
    }

    /// Three columns: now (feels like, humidity, wind), today (high / low, precipitation, UV),
    /// then the next sunrise and sunset and tomorrow.
    private func details(_ report: WeatherReport) -> some View {
        let c = report.current
        let today = module.upcomingDays.first ?? report.today
        let tomorrow = module.upcomingDays.dropFirst().first
        let sun = module.sunEvents
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
            GridRow {
                DetailItem(label: "Feels like", value: format.temperature(c.feelsLike))
                DetailItem(label: "Humidity", value: "\(Int(c.humidity.rounded()))%")
                DetailItem(label: "Wind", value: "\(format.wind(c.windSpeed)) \(WeatherFormat.compass(c.windDirection))")
            }
            GridRow {
                DetailItem(label: "High / low", value: today.map { "\(format.temperature($0.high)) / \(format.temperature($0.low))" } ?? "--")
                DetailItem(label: "Precipitation", value: today?.rainChance.map { "\($0)%" } ?? "--")
                DetailItem(label: "UV index", value: WeatherFormat.uv(c.uvIndex))
            }
            GridRow {
                ForEach(0..<2, id: \.self) { i in
                    if i < sun.count {
                        SunEventItem(event: sun[i], timeZone: report.timeZone)
                    } else {
                        Color.clear.frame(width: 1, height: 1)
                    }
                }
                if let tomorrow {
                    TomorrowItem(day: tomorrow, format: format)
                }
            }
        }
        .fixedSize()
    }
}

/// The place over the temperature: the typed city, or the Mac's location by name with the
/// location arrow (it follows the Mac); "My Location" until a name is found.
private struct PlaceLabel: View {
    let report: WeatherReport

    var body: some View {
        HStack(spacing: 4) {
            if report.placeName == nil {
                Image(systemName: "location.fill").font(.system(size: 9))
            }
            Text(report.displayName ?? "My Location")
                .font(.system(size: 11, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .help(report.placeName == nil ? "The Mac's location" : "The city typed in Settings")
    }
}

/// "Sunset" over its symbol in its own colours and the time.
private struct SunEventItem: View {
    let event: WeatherSunEvent
    let timeZone: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(event.kind == .sunrise ? "Sunrise" : "Sunset")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Image(systemName: event.kind == .sunrise ? "sunrise.fill" : "sunset.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 11))
                Text(WeatherFormat.hour(event.time, timeZone: timeZone))
                    .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Tomorrow" over its symbol and high / low; the condition is in the help.
private struct TomorrowItem: View {
    let day: WeatherReport.Day
    let format: WeatherFormat

    var body: some View {
        let name = WeatherCondition(code: day.code).name
        VStack(alignment: .leading, spacing: 0) {
            Text("Tomorrow").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                WeatherSymbol(code: day.code, isDay: true, size: 11)
                Text("\(format.temperature(day.high)) / \(format.temperature(day.low))")
                    .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .help("Tomorrow: \(name)")
    }
}

private struct DetailItem: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The next hours: the hour, its symbol, the temperature, and the rain chance when it is 20%
/// or more.
private struct HourStrip: View {
    let hours: [WeatherReport.Hour]
    let now: Date
    let timeZone: TimeZone
    let format: WeatherFormat
    var compact: Bool

    var body: some View {
        HStack(spacing: 0) {
            ForEach(hours, id: \.time) { hour in
                VStack(spacing: compact ? 2 : 4) {
                    Text(WeatherFormat.hourLabel(hour.time, now: now, timeZone: timeZone))
                        .font(.system(size: compact ? 10 : 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    WeatherSymbol(code: hour.code, isDay: hour.isDay, size: compact ? 13 : 17)
                        .frame(height: compact ? 16 : 22)
                    Text(format.temperature(hour.temperature))
                        .font(.system(size: compact ? 11 : 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    if !compact {
                        Text(rain(hour) ?? " ")
                            .font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.cyan)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, compact ? 0 : 8)
        .background {
            if !compact { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.fill.quinary) }
        }
    }

    private func rain(_ hour: WeatherReport.Hour) -> String? {
        guard let chance = hour.rainChance, chance >= 20 else { return nil }
        return "\(chance)%"
    }
}

/// A row that scrolls sideways (trackpad swipe or Shift-scroll), its far edge fading to say there
/// is more; a short line when there is nothing to show. Render tests draw the first cells.
private struct WeatherScrollStrip<Content: View>: View {
    let empty: String
    let isEmpty: Bool
    @ViewBuilder let content: Content
    @Environment(\.staticListRender) private var staticRender

    static var height: CGFloat { 78 }

    var body: some View {
        Group {
            if isEmpty {
                Text(empty).font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if staticRender {
                // In an overlay, so a long row cannot widen the tab.
                Color.clear
                    .overlay(alignment: .leading) {
                        HStack(spacing: 0) { content }.padding(.horizontal, 4).fixedSize()
                    }
                    .clipped()
                    .mask(fade)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) { content }
                        .scrollTargetLayout()
                        .padding(.horizontal, 4)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .mask(fade)
            }
        }
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.fill.quinary))
    }

    private var fade: some View {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.93),
                               .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
    }
}

/// One hour: the hour, its symbol, the temperature, and the rain chance when it is 20% or more.
private struct HourCell: View {
    let hour: WeatherReport.Hour
    let now: Date
    let timeZone: TimeZone
    let format: WeatherFormat

    var body: some View {
        VStack(spacing: 3) {
            Text(WeatherFormat.hourLabel(hour.time, now: now, timeZone: timeZone))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            WeatherSymbol(code: hour.code, isDay: hour.isDay, size: 16).frame(height: 20)
            Text(format.temperature(hour.temperature))
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
            RainChance(chance: hour.rainChance)
        }
        .frame(width: 44)
        .accessibilityElement(children: .combine)
    }
}

/// One day: the weekday, its symbol, the high and the low, and the rain chance when it is 20%
/// or more.
private struct DayCell: View {
    let day: WeatherReport.Day
    let now: Date
    let timeZone: TimeZone
    let format: WeatherFormat

    var body: some View {
        VStack(spacing: 3) {
            Text(WeatherFormat.dayLabel(day.date, now: now, timeZone: timeZone))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            WeatherSymbol(code: day.code, isDay: true, size: 16).frame(height: 20)
            HStack(spacing: 5) {
                Text(format.temperature(day.high))
                Text(format.temperature(day.low)).foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
            RainChance(chance: day.rainChance)
        }
        .frame(width: 64)
        .accessibilityElement(children: .combine)
    }
}

private struct RainChance: View {
    let chance: Int?

    var body: some View {
        Text(chance.flatMap { $0 >= 20 ? "\($0)%" : nil } ?? " ")
            .font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(.cyan)
    }
}

/// Hours over Days, beside the strip: a pill in the weather blue slides between the two (DESIGN.md: a segmented
/// choice inside a module is a sliding pill in the module's colour).
private struct WeatherStripSwitch: View {
    let selection: WeatherStrip
    let select: (WeatherStrip) -> Void

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ForEach(WeatherStrip.allCases, id: \.self) { item in
                Button { select(item) } label: {
                    Text(item == .hours ? "Hours" : "Days")
                        .lineLimit(1)
                        .frame(width: 52, height: 22)
                }
                .buttonStyle(StripSegmentStyle(selected: item == selection, pill: pill))
                .accessibilityAddTraits(item == selection ? .isSelected : [])
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(2)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1.0), value: selection)
    }
}

private struct StripSegmentStyle: ButtonStyle {
    let selected: Bool
    let pill: Namespace.ID

    func makeBody(configuration: Configuration) -> some View {
        StripSegmentBody(configuration: configuration, selected: selected, pill: pill)
    }
}

private struct StripSegmentBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let pill: Namespace.ID
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .foregroundStyle(selected ? AnyShapeStyle(.white) : hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .background {
                if selected {
                    Capsule().fill(WeatherModule.hue)
                        .matchedGeometryEffect(id: "pill", in: pill)
                        .transition(.opacity)
                } else if hovered {
                    Capsule().fill(.fill.tertiary)
                }
            }
            .contentShape(Capsule())
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.25, dampingFraction: 1.0), value: hovered)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.25, dampingFraction: 1.0),
                       value: configuration.isPressed)
    }
}

// MARK: Home widget

/// The Weather glance on Home: symbol, temperature and today's high and low, the day line, then
/// the next five hours.
struct WeatherWidgetView: View {
    let module: WeatherModule
    private let format = WeatherFormat()

    var body: some View {
        Group {
            if let report = module.report {
                content(report)
            } else {
                WeatherStateView(module: module, compact: true)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func content(_ report: WeatherReport) -> some View {
        let stale = module.isStale
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                WeatherSymbol(code: report.current.code, isDay: report.current.isDay, size: 24)
                Text(format.temperature(report.current.temperature))
                    .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(stale ? .tertiary : .primary)
                VStack(alignment: .leading, spacing: 0) {
                    Text(report.displayName ?? WeatherCondition(code: report.current.code).name)
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if stale {
                        StaleMark(report: report, now: module.now)
                    } else if let today = report.today {
                        Text("H \(format.temperature(today.high))  L \(format.temperature(today.low))")
                            .font(.system(size: 11, design: .rounded)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if let summary = module.shortSummary {
                Text(summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).help(summary)
            }
            HourStrip(hours: Array(module.upcomingHours.prefix(5)), now: module.now, timeZone: report.timeZone,
                      format: format, compact: true)
        }
    }
}
