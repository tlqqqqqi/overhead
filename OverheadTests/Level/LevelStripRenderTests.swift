import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Renders the strip as the shell draws it (the level shape, black, with the strip inside) at
/// the MacBook Air's notch size into a temporary folder (`overhead-level-renders`), and reads
/// the bar back from the pixels: its fill follows the level, in the kind's colour.
@MainActor
struct LevelStripRenderTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-level-renders")
    /// The Air's notch in panel coordinates (PanelControllerTests).
    static let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)
    static let scale: CGFloat = 2

    private struct RGB { let r: Int, g: Int, b: Int }

    private enum Tint {
        case green, yellow, red
        func matches(_ p: RGB) -> Bool {
            switch self {
            case .green: p.g > 140 && p.r < 130 && p.b < 150
            case .yellow: p.r > 170 && p.g > 140 && p.b < 110
            case .red: p.r > 60 && p.r > 2 * p.g && p.r > 2 * p.b
            }
        }
    }

    private func render(_ item: LevelItem, name: String) throws -> (CGImage, URL) {
        let metrics = ShellLook.metrics(for: .level(item), notch: Self.notch)
        let shape = NotchShape(bottomRadius: metrics.bottomRadius, earRadius: metrics.earRadius)
        let view = shape
            .fill(.black)
            .overlay { LevelStripView(item: item, notchWidth: Self.notch.width).clipShape(shape) }
            .frame(width: metrics.bodyFrame.width + 2 * metrics.earRadius, height: metrics.bodyFrame.height)
            .padding(8)
            .background(Color(white: 0.55))   // a light menu bar behind, so the shape's edge shows
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = Self.scale
        let image = try #require(renderer.cgImage)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("\(name).png")
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: url)
        return (image, url)
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }

    /// The bar on the strip's middle row, right of the notch: the first run of non-black
    /// pixels there, and the share of it in the tint.
    private func barFill(_ image: CGImage, tint: Tint) -> (length: Int, fill: Double) {
        let data = pixels(image)
        let pad = Int(8 * Self.scale)
        let row = pad + Int(Self.notch.height / 2 * Self.scale)
        let metrics = ShellLook.metrics(for: .level(LevelItem(kind: .volume, value: 0)), notch: Self.notch)
        let notchRightX = pad + Int((metrics.earRadius + ShellLook.levelSideWidth + Self.notch.width) * Self.scale)
        func pixel(_ x: Int) -> RGB {
            let i = (row * image.width + x) * 4
            return RGB(r: Int(data[i]), g: Int(data[i + 1]), b: Int(data[i + 2]))
        }
        var x = notchRightX
        while x < image.width, max(pixel(x).r, pixel(x).g, pixel(x).b) < 20 { x += 1 }
        var length = 0
        var tinted = 0
        while x < image.width, max(pixel(x).r, pixel(x).g, pixel(x).b) >= 20 {
            length += 1
            if tint.matches(pixel(x)) { tinted += 1 }
            x += 1
        }
        return (length, length == 0 ? 0 : Double(tinted) / Double(length))
    }

    @Test(arguments: [
        (LevelItem(kind: .volume, value: 0.44), "volume-44"),
        (LevelItem(kind: .volume, value: 0.13), "volume-13"),
        (LevelItem(kind: .volume, value: 1.0), "volume-100"),
        (LevelItem(kind: .brightness, value: 0.81), "brightness-81"),
    ])
    func theBarFillFollowsTheLevelInTheKindsColour(item: LevelItem, name: String) throws {
        let (image, _) = try render(item, name: name)
        let metrics = ShellLook.metrics(for: .level(item), notch: Self.notch)
        #expect(image.width == Int((metrics.bodyFrame.width + 2 * metrics.earRadius + 16) * Self.scale))
        let bar = barFill(image, tint: item.kind == .volume ? .green : .yellow)
        // About 70 pt long.
        #expect(abs(bar.length - Int(LevelStripView.barSize.width * Self.scale)) <= 4, "bar length \(bar.length)")
        #expect(abs(bar.fill - item.value) <= 0.05, "\(name): fill \(bar.fill)")
    }

    @Test func mutedShowsAWholeDimRedBar() throws {
        let item = LevelItem(kind: .volume, value: 0.44, muted: true)
        let (image, _) = try render(item, name: "volume-muted")
        let bar = barFill(image, tint: .red)
        #expect(bar.fill >= 0.9, "muted fill \(bar.fill)")
        #expect(barFill(image, tint: .green).fill == 0)
    }

    /// Bright (white) pixels on the strip's middle rows between two x positions in points of
    /// the shape's own frame (ears included), and the extent they cover.
    private func whites(_ image: CGImage, from x0: CGFloat, to x1: CGFloat) -> (count: Int, minX: CGFloat?, maxX: CGFloat?) {
        let data = pixels(image)
        let pad = 8 * Self.scale
        var count = 0
        var minX: CGFloat?
        var maxX: CGFloat?
        let rows = Int(pad + 6 * Self.scale)..<Int(pad + (Self.notch.height - 6) * Self.scale)
        for x in Int(pad + x0 * Self.scale)..<Int(pad + x1 * Self.scale) {
            for row in rows {
                let i = (row * image.width + x) * 4
                if data[i] > 200, data[i + 1] > 200, data[i + 2] > 200 {
                    count += 1
                    let point = (CGFloat(x) - pad) / Self.scale
                    minX = min(minX ?? point, point)
                    maxX = max(maxX ?? point, point)
                }
            }
        }
        return (count, minX, maxX)
    }

    /// Geometry of the level shape's frame, ears included.
    private var frame: (ear: CGFloat, side: CGFloat, width: CGFloat) {
        let metrics = ShellLook.metrics(for: .level(LevelItem(kind: .volume, value: 0)), notch: Self.notch)
        return (metrics.earRadius, ShellLook.levelSideWidth, metrics.bodyFrame.width + 2 * metrics.earRadius)
    }

    @Test func theStripIsCompactAndItsContentFitsEachSide() throws {
        #expect(ShellLook.levelSideWidth <= 90)
        let (image, _) = try render(LevelItem(kind: .volume, value: 1.0), name: "volume-100-fit")
        let f = frame
        let right = whites(image, from: f.ear + f.side + Self.notch.width, to: f.width)
        let number = try #require(right.maxX)
        // The number ends inside the body, clear of its rounded end.
        #expect(number <= f.width - f.ear - 4, "number ends at \(number)")
        let bar = barFill(image, tint: .green)
        #expect(bar.length > 0)
    }

    @Test func leftOfTheCameraOnlyTheSymbolShows() throws {
        let (image, _) = try render(LevelItem(kind: .brightness, value: 0.81), name: "brightness-81-left")
        let f = frame
        let left = whites(image, from: 0, to: f.ear + f.side)
        let minX = try #require(left.minX)
        let maxX = try #require(left.maxX)
        // One symbol about 17-23 pt wide; a label would run on past it.
        #expect(maxX - minX <= 26, "left content spans \(maxX - minX) pt")
    }

    @Test func theVolumeSymbolLightsItsWavesWithTheLevel() throws {
        #expect(LevelStripView.symbolValue(for: LevelItem(kind: .volume, value: 0.13)) == 0.13)
        #expect(LevelStripView.symbolValue(for: LevelItem(kind: .volume, value: 0.5, muted: true)) == nil)
        // sun.max.fill has no variable value (probed on this Mac): nothing passed.
        #expect(LevelStripView.symbolValue(for: LevelItem(kind: .brightness, value: 0.81)) == nil)
        let f = frame
        let (low, _) = try render(LevelItem(kind: .volume, value: 0.13), name: "volume-13")
        let (high, _) = try render(LevelItem(kind: .volume, value: 1.0), name: "volume-100")
        let lit13 = whites(low, from: 0, to: f.ear + f.side).count
        let lit100 = whites(high, from: 0, to: f.ear + f.side).count
        #expect(lit13 < lit100 * 3 / 4, "white symbol pixels: 13% \(lit13), 100% \(lit100)")
    }

    @Test func theStripSaysWhatItShows() {
        #expect(LevelStripView.symbol(for: LevelItem(kind: .volume, value: 0.13)) == "speaker.wave.3.fill")
        #expect(LevelStripView.symbol(for: LevelItem(kind: .volume, value: 1)) == "speaker.wave.3.fill")
        #expect(LevelStripView.symbol(for: LevelItem(kind: .volume, value: 0.5, muted: true)) == "speaker.slash.fill")
        #expect(LevelStripView.symbol(for: LevelItem(kind: .brightness, value: 0.81)) == "sun.max.fill")
        #expect(LevelItem(kind: .volume, value: 0.44, muted: true).percent == 0)
        #expect(LevelItem(kind: .brightness, value: 0.81).percent == 81)
    }
}
