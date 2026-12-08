import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Renders the Home widget, the System tab's overview and every detail page at their real sizes, on black,
/// for a look at the space without the Mac. Writes PNGs only when the worktree's
/// `.agent/renders/` folder exists (it is not committed), so a normal test run writes nothing.
@MainActor
struct SystemRenderTests {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".agent/renders", isDirectory: true)

    @Test func everyPageRendersAtTheContentSize() throws {
        let size = SystemBody.content(section: SystemBody.section)
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        module.apply(Self.sampleSnapshot())

        var pages: [(String, SystemDetail?)] = [("overview", nil)]
        pages += SystemDetail.allCases.map { ("\($0)", $0) }
        for (name, detail) in pages {
            module.detail = detail
            let view = SystemTab(module: module)
                .frame(width: size.width, height: size.height)
                .padding(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.staticListRender, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int((size.width + 32) * 2))
            try Self.write(image, name: name)
        }
    }

    /// the fill under the line vanished after a while. With an idle CPU's
    /// long-running window (the line in the bottom tenth), the pixels just under the line are
    /// still tinted in the hue (at least a tenth of full green; it was 3 of 255 with the
    /// gradient anchored to the frame's top).
    @Test func theFillUnderALowLineStaysVisibleAfterALongRun() throws {
        var ring = RingBuffer(capacity: 120)
        for index in 0..<1_200 { ring.append(0.06 + 0.02 * Double(index % 2)) }
        let size = CGSize(width: 76, height: 60)
        let view = Sparkline(values: ring.values, count: ring.appended, maxValue: 1, color: Color(red: 0, green: 1, blue: 0), interval: 2)
            .frame(width: size.width, height: size.height)
            .background(Color.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let green = Self.greens(image)
        // The line sits at about 0.93 of the height; 2 pt under it, left, middle and right.
        let row = Int(size.height * 0.92) + 3
        for x in [6, 38, 70] {
            #expect(green[row * image.width + x] >= 25, "x \(x): green \(green[row * image.width + x])")
        }
        // Above the line stays black.
        #expect(green[10 * image.width + 38] < 8)
    }

    /// The green channel of every pixel, row by row from the top.
    static func greens(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 1, to: pixels.count, by: 4).map { pixels[$0] }
    }

    @Test func theHomeWidgetRendersAtItsRowSize() throws {
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        module.apply(Self.sampleSnapshot())
        // docs/modules.md, Home: a widget gets about 118 pt of height and the width it asks for.
        let view = SystemHomeWidget(module: module)
            .frame(width: SystemHomeWidget.width, height: 118)
            .padding(8)
            .background(.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int((SystemHomeWidget.width + 16) * 2))
        try Self.write(image, name: "home")
    }

    /// Battery and Temperature start from the left like the other tiles. A short
    /// stored history (temperature every 30 s, a fresh battery log) still fills the tile's graph
    /// from its left edge; the overview renders as `system-overview-short.png`.
    @Test func aShortBatteryAndTemperatureHistoryFillsTheTileFromTheLeft() throws {
        let line = Sparkline(values: [40, 42, 41, 43, 44, 42, 41, 40, 42, 43], count: 10, maxValue: 100,
                             color: Color(red: 0, green: 1, blue: 0), interval: 2, gradientSpace: .area, fillsWidth: true)
            .frame(width: 76, height: 60)
            .background(Color.black)
        let renderer = ImageRenderer(content: line)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let green = Self.greens(image)
        // Just under the line (about y 36), at the left edge, the fill is there.
        #expect(green[39 * image.width + 2] >= 25)

        let size = SystemBody.content(section: SystemBody.section)
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        var snapshot = Self.sampleSnapshot()
        snapshot.history[.battery] = (0..<40).map { 0.8 - Double($0) * 0.002 }
        snapshot.history[.temperature] = [41, 43, 42, 44, 45, 43, 42, 41, 43, 44, 46, 44]
        snapshot.historyCounts = snapshot.history.mapValues(\.count)
        module.apply(snapshot)
        let view = SystemTab(module: module)
            .frame(width: size.width, height: size.height)
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
            .background(.black)
            .environment(\.colorScheme, .dark)
        let overview = ImageRenderer(content: view)
        overview.scale = 2
        try Self.write(try #require(overview.cgImage), name: "overview-short")
    }

    @MainActor private static func write(_ image: CGImage, name: String) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        // App icons switch the renderer's output to HDR, which reads dim in a PNG viewer.
        let data = try #require(NSBitmapImageRep(cgImage: VPNRenderOutput.sRGB(image) ?? image).representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("system-\(name).png"))
    }

    /// Plausible figures with a full live window, as the seeded and hidden-fed sampler keeps
    /// it; nothing personal.
    static func sampleSnapshot() -> StatsSnapshot {
        var s = StatsSnapshot()
        s.time = 1
        s.cpu = CPUStats(cores: (0..<8).map { index in
            CoreUsage(kind: index < 4 ? .efficiency : .performance, load: CoreLoad(user: 0.1 + Double(index) * 0.06, system: 0.05))
        }, loadAverage: [2.31, 2.05, 1.88], uptime: 200_000)
        s.memory = MemoryStats(MemoryRaw(
            totalBytes: 16_000_000_000, pageSize: 1, free: 2_000_000_000, active: 0, inactive: 0, speculative: 0,
            wired: 2_500_000_000, compressed: 1_200_000_000, internal: 7_000_000_000, purgeable: 0, external: 3_000_000_000,
            pressureLevel: 1, swapUsedBytes: 400_000_000, swapTotalBytes: 1_000_000_000
        ))
        s.gpu = GPUStats(utilization: 0.41, renderer: 0.38, tiler: 0.3, memoryInUseBytes: 482_000_000)
        s.network = NetworkStats(interfaces: [
            InterfaceRate(name: "en0", inPerSecond: 1_234_000, outPerSecond: 86_000, address: "192.0.2.10"),
            InterfaceRate(name: "utun4", inPerSecond: 12_000, outPerSecond: 3_000),
        ], primary: "en0")
        s.disk = DiskStats(readPerSecond: 65_000_000, writePerSecond: 1_800_000, freeBytes: 26_000_000_000, totalBytes: 245_000_000_000)
        s.battery = BatteryRaw(percent: 75, isCharging: false, onAC: false, minutesToEmpty: 272)
        s.batteryDetails = BatteryDetails(cycleCount: 112, healthPercent: 96, batteryWatts: -6.4, systemWatts: 7.1)
        s.thermal = .nominal
        s.sensors = try? SensorStats(readings: [
            SensorReading(name: "PMU tdie1", celsius: 42), SensorReading(name: "PMU tdie2", celsius: 40),
            SensorReading(name: "gas gauge battery", celsius: 28), SensorReading(name: "NAND CH0 temp", celsius: 33),
            SensorReading(name: "PMU tdev1", celsius: 35), SensorReading(name: "PMU tdev2", celsius: 36),
        ], fans: [])
        // Apple's own bundles (their icons draw), a helper with its app's icon, a command-line
        // agent and a plain tool; invented folders only.
        let named: [(String, String?)] = [
            ("WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer"),
            ("Safari", "/Applications/Safari.app/Contents/MacOS/Safari"),
            ("Safari Web Content", "/Applications/Safari.app/Contents/Frameworks/Helper.app/Contents/MacOS/Safari Web Content"),
            ("2.1.337", "/Users/x/.local/share/claude/versions/2.1.337"),
            ("Music", "/System/Applications/Music.app/Contents/MacOS/Music"),
            ("Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
            ("mds_stores", nil),
        ]
        let processes = named.enumerated().map { index, entry in
            ProcessUsage(pid: Int32(100 + index), name: entry.0, cpu: 0.3 / Double(index + 1), memoryBytes: UInt64(900_000_000 / (index + 1)),
                         display: ProcessNaming.display(path: entry.1, processName: entry.0, cwd: "/Users/x/Projects/Overhead", scope: .process))
        }
        s.processes = ProcessList(byCPU: processes, byMemory: processes)
        s.appNetwork = [
            AppNetworkUsage(pid: 101, name: "Safari", inPerSecond: 1_100_000, outPerSecond: 40_000,
                            display: ProcessNaming.display(path: "/Applications/Safari.app/Contents/MacOS/Safari", processName: "Safari", cwd: nil, scope: .process)),
            AppNetworkUsage(pid: 103, name: "2.1.337", inPerSecond: 12_000, outPerSecond: 3_000,
                            display: ProcessNaming.display(path: "/Users/x/.local/share/claude/versions/2.1.337", processName: "2.1.337",
                                                           cwd: "/Users/x/Projects/Overhead", scope: .process)),
        ]
        for group in MetricGroup.allCases { s.availability[group] = .available }
        s.availability[.power] = .unavailable("frozen")

        func wave(_ count: Int, base: Double, swing: Double, period: Double) -> [Double] {
            (0..<count).map { base + swing * sin(Double($0) / period) + swing * 0.4 * sin(Double($0) / 3.1) }
        }
        let user = wave(120, base: 0.22, swing: 0.08, period: 9)
        let system = wave(120, base: 0.08, swing: 0.03, period: 5)
        s.history = [
            .cpu: zip(user, system).map(+), .cpuUser: user, .cpuSystem: system,
            .memory: wave(120, base: 0.72, swing: 0.02, period: 20),
            .gpu: wave(120, base: 0.35, swing: 0.15, period: 7),
            .networkIn: wave(120, base: 800_000, swing: 600_000, period: 4).map { max($0, 0) },
            .networkOut: wave(120, base: 60_000, swing: 50_000, period: 6).map { max($0, 0) },
            .diskRead: wave(120, base: 20_000_000, swing: 25_000_000, period: 3).map { max($0, 0) },
            .diskWrite: wave(120, base: 1_500_000, swing: 1_200_000, period: 5).map { max($0, 0) },
            .battery: (0..<120).map { 0.8 - Double($0) * 0.0004 },
            .temperature: wave(120, base: 41, swing: 3, period: 8),
        ]
        s.historyCounts = s.history.mapValues(\.count)
        return s
    }
}

/// Every coloured pixel of the
/// overview's graphs lies inside its own tile's rounded card, none in the gaps between tiles,
/// with a stretched slow series (Temperature, Battery) and long and short windows alike.
@MainActor
struct TileClippingTests {
    @Test func everyGraphPixelStaysInsideItsOwnTile() throws {
        let size = SystemBody.content(section: SystemBody.section)
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        var snapshot = SystemRenderTests.sampleSnapshot()
        // A few temperature points (stretched from the left edge) and full windows elsewhere.
        snapshot.history[.temperature] = [41, 44, 39, 46]
        snapshot.historyCounts[.temperature] = 4
        snapshot.history[.battery] = Array(repeating: 75, count: 120)
        snapshot.historyCounts[.battery] = 400
        module.apply(snapshot)
        let view = SystemTab(module: module)
            .frame(width: size.width, height: size.height)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.staticListRender, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let frames = TileGridLayout.frames(count: SystemTiles.tiles(module.snapshot).count, in: size, spacing: SystemTab.spacing)
        // One point of slack for the anti-aliased edge of the clip.
        let cards = frames.map { Path(roundedRect: $0.insetBy(dx: -1, dy: -1), cornerRadius: SystemTab.cornerRadius + 1, style: .continuous) }
        let pixels = Self.rgba(image)
        var outside: [CGPoint] = []
        for y in 0..<image.height {
            for x in 0..<image.width {
                let at = (y * image.width + x) * 4
                let channels = [pixels[at], pixels[at + 1], pixels[at + 2]].map(Int.init)
                // A graph's hue: saturated, not the grey of a card or a caption.
                guard channels.max()! - channels.min()! > 40 else { continue }
                let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if !cards.contains(where: { $0.contains(point) }) { outside.append(point) }
            }
        }
        #expect(outside.isEmpty, "\(outside.count) coloured pixels outside every tile, first \(outside.prefix(3))")
    }

    static func rgba(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }
}

/// (screenshot on eab41dc: "temperature now is not in the
/// window, a bit to the left more. and also cut in the center"). Temperature is read every
/// 30 s while hidden, so its live window is the whole stored hour: on eab41dc each time the
/// app was closed became NaN slots, a blank on the left and a hole in the middle. After a
/// relaunch the graph runs unbroken from its tile's left edge to its right edge.
@MainActor
struct TemperatureRelaunchTests {
    @Test func theTemperatureGraphFillsItsTileAfterARelaunch() async throws {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        // A reading every 30 s over the last hour, with the app closed for 22 and 4 minutes.
        for index in 1...120 {
            let time = now - 3_600 + Double(index) * 30
            if (now - 2_400..<now - 1_080).contains(time) || (now - 900..<now - 660).contains(time) { continue }
            archive.add(.temperature, 40 + Double(index % 7), at: time)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-temperature-\(UUID().uuidString)")
            .appendingPathComponent("system-history.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url)
        #expect(await store.save(archive))
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: store, wallClock: { now })
        await sampler.restoreHistory(visibility: .hidden)
        await sampler.show(.hidden, detail: nil)
        let seeded = await sampler.tick(at: 0).history[.temperature] ?? []
        #expect(seeded.count >= 60)
        #expect(seeded.allSatisfy { $0.isFinite }, "no hole for the closed time")

        var snapshot = SystemRenderTests.sampleSnapshot()
        snapshot.history[.temperature] = seeded
        snapshot.historyCounts[.temperature] = seeded.count
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        module.apply(snapshot)
        let size = SystemBody.content(section: SystemBody.section)
        let view = SystemTab(module: module)
            .frame(width: size.width, height: size.height)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.staticListRender, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let tiles = SystemTiles.tiles(module.snapshot)
        let index = try #require(tiles.firstIndex { $0.series == .temperature })
        let tile = TileGridLayout.frames(count: tiles.count, in: size, spacing: SystemTab.spacing)[index]
        let graph = MetricTileLayout(size: tile.size).graph.offsetBy(dx: tile.minX, dy: tile.minY)
        let pixels = TileClippingTests.rgba(image)
        func tinted(column x: Int) -> Bool {
            (Int(graph.minY)..<Int(graph.maxY) - 2).contains { y in
                let at = (y * image.width + x) * 4
                return Int(pixels[at]) - Int(pixels[at + 2]) > 30
            }
        }
        // Every column across the graph, from 4 pt in from the left edge to 4 pt from the right.
        let empty = (Int(graph.minX) + 4..<Int(graph.maxX) - 4).filter { !tinted(column: $0) }
        #expect(empty.isEmpty, "\(empty.count) columns without the graph, first \(empty.prefix(3)) (tile \(tile))")
    }
}
