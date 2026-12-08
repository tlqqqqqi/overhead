import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// A peek may carry one battery ring at its right: green, orange at 20% and below.
/// Renders land in a temporary folder (`overhead-peek-renders`) to be looked at.
@MainActor
struct PeekRingTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-peek-renders")

    private static let size = CGSize(width: ShellLook.peekWidth, height: 44)

    private func item(ring: Double?) -> PeekItem {
        PeekItem(key: "bluetooth.connected", text: "Test Buds connected", symbol: "airpodspro", tint: .white, ring: ring)
    }

    /// Renders the peek's content on black, writes it as a PNG and returns its pixels.
    private func render(_ item: PeekItem, _ name: String) throws -> NSBitmapImageRep {
        let view = PeekContent(item: item)
            .padding(.horizontal, ShellLook.earRadius + 16)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: Self.folder.appendingPathComponent("\(name).png"))
        return bitmap
    }

    private enum Hue { case green, orange }

    /// Pixels of a clearly green or orange colour in the right quarter of the image.
    private func count(_ hue: Hue, in bitmap: NSBitmapImageRep) -> Int {
        var found = 0
        for x in (bitmap.pixelsWide * 3 / 4)..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
                switch hue {
                case .green: if g > 0.55, r < 0.45, b < 0.55 { found += 1 }
                case .orange: if r > 0.8, g > 0.4, g < 0.75, b < 0.3 { found += 1 }
                }
            }
        }
        return found
    }

    @Test func aFullRingIsGreenAndALowOneOrange() {
        #expect(PeekItem.ringTint(for: 0.92) == .green)
        #expect(PeekItem.ringTint(for: 0.21) == .green)
        #expect(PeekItem.ringTint(for: 0.20) == .orange)
        #expect(PeekItem.ringTint(for: 0.15) == .orange)
    }

    @Test func aPeekWithARingDrawsItAtTheRight() throws {
        let full = try render(item(ring: 0.92), "peek-ring-92")
        #expect(count(.green, in: full) > 20)
        #expect(count(.orange, in: full) == 0)

        let low = try render(item(ring: 0.15), "peek-ring-15")
        #expect(count(.orange, in: low) > 5)
        #expect(count(.green, in: low) == 0)
    }

    @Test func aPeekWithoutARingDrawsNoRing() throws {
        let plain = try render(item(ring: nil), "peek-no-ring")
        #expect(count(.green, in: plain) == 0)
        #expect(count(.orange, in: plain) == 0)
    }

    /// The battery number sits inside the ring, like the macOS battery pill: white pixels in
    /// the middle of the green ring's box, and the ring stays within the notch height.
    @Test func theBatteryNumberIsDrawnInsideTheRing() throws {
        #expect(BatteryRing.text(for: 0.77) == "77")
        #expect(BatteryRing.text(for: 1.0) == "100")
        #expect(BatteryRing.size <= 32)

        let bitmap = try render(item(ring: 0.77), "peek-ring-77")
        var box: (minX: Int, maxX: Int, minY: Int, maxY: Int)?
        for x in (bitmap.pixelsWide * 3 / 4)..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.greenComponent > 0.55, c.redComponent < 0.45, c.blueComponent < 0.55 else { continue }
                box = (min(box?.minX ?? x, x), max(box?.maxX ?? x, x), min(box?.minY ?? y, y), max(box?.maxY ?? y, y))
            }
        }
        let ring = try #require(box)
        let inset = (ring.maxX - ring.minX) / 4
        var white = 0
        for x in (ring.minX + inset)...(ring.maxX - inset) {
            for y in (ring.minY + inset)...(ring.maxY - inset) {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.redComponent > 0.8, c.greenComponent > 0.8, c.blueComponent > 0.8 { white += 1 }
            }
        }
        #expect(white > 10, "white pixels inside the ring: \(white)")
    }
}
