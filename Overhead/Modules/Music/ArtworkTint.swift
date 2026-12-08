import AppKit
import SwiftUI

/// The cover's one dominant, readable colour (DESIGN.md `contentTint`): the most weighted
/// colourful hue, lifted until it has at least 4.5:1 contrast on black. A gray cover has none.
enum ArtworkTint {
    struct RGB: Equatable {
        var r: Double
        var g: Double
        var b: Double

        var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    }

    private static let hueBins = 12
    /// Pixels less saturated or darker than this do not count as colour.
    private static let minSaturation = 0.25
    private static let minBrightness = 0.15
    /// Below this share of colourful weight the cover is gray.
    private static let minColourShare = 0.05

    static func color(of image: NSImage) -> Color? {
        rgb(of: image).map { readable($0).color }
    }

    /// The image drawn into a small bitmap, then `dominant`.
    static func rgb(of image: NSImage) -> RGB? {
        let side = 24
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return nil }
        var pixels: [RGB] = []
        pixels.reserveCapacity(side * side)
        for index in 0..<(side * side) {
            let base = index * 4
            guard data[base + 3] > 128 else { continue }
            pixels.append(RGB(r: Double(data[base]) / 255, g: Double(data[base + 1]) / 255, b: Double(data[base + 2]) / 255))
        }
        return dominant(pixels)
    }

    /// The average colour of the hue bin with the most saturation-weighted pixels.
    static func dominant(_ pixels: [RGB]) -> RGB? {
        guard !pixels.isEmpty else { return nil }
        var weight = [Double](repeating: 0, count: hueBins)
        var sum = [RGB](repeating: RGB(r: 0, g: 0, b: 0), count: hueBins)
        for pixel in pixels {
            let (hue, saturation, brightness) = hsb(pixel)
            guard saturation >= minSaturation, brightness >= minBrightness else { continue }
            let bin = min(Int(hue * Double(hueBins)), hueBins - 1)
            let w = saturation * brightness
            weight[bin] += w
            sum[bin].r += pixel.r * w
            sum[bin].g += pixel.g * w
            sum[bin].b += pixel.b * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }),
              weight[best] / Double(pixels.count) >= minColourShare else { return nil }
        let w = weight[best]
        return RGB(r: sum[best].r / w, g: sum[best].g / w, b: sum[best].b / w)
    }

    /// WCAG contrast of the colour against pure black.
    static func contrastOnBlack(_ color: RGB) -> Double {
        (luminance(color) + 0.05) / 0.05
    }

    /// Mixed toward white in small steps until it reaches 4.5:1 on black; a readable colour is
    /// kept as it is.
    static func readable(_ color: RGB) -> RGB {
        var mixed = color
        var step = 0.0
        while contrastOnBlack(mixed) < 4.5, step < 1 {
            step += 0.05
            mixed = RGB(
                r: color.r + (1 - color.r) * step,
                g: color.g + (1 - color.g) * step,
                b: color.b + (1 - color.b) * step
            )
        }
        return mixed
    }

    private static func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private static func hsb(_ c: RGB) -> (Double, Double, Double) {
        let maxV = max(c.r, c.g, c.b)
        let minV = min(c.r, c.g, c.b)
        let delta = maxV - minV
        let saturation = maxV == 0 ? 0 : delta / maxV
        var hue = 0.0
        if delta > 0 {
            if maxV == c.r {
                hue = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxV == c.g {
                hue = (c.b - c.r) / delta + 2
            } else {
                hue = (c.r - c.g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, saturation, maxV)
    }
}
