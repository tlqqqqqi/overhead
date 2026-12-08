import AppKit
import CoreGraphics
import SwiftUI
import Testing

/// Colour measurements on a rendered image, in points: how much of a region is calendar red,
/// dim red (a disabled red button) or system-accent blue, and where the red sits.
struct RenderPixels {
    private let data: [UInt8]
    private let width: Int
    private let height: Int
    /// Pixels per point.
    let scale: CGFloat

    init(_ image: CGImage, pointWidth: CGFloat) throws {
        let width = image.width, height = image.height
        self.width = width
        self.height = height
        scale = CGFloat(width) / pointWidth
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn)
        data = bytes
    }

    enum Tone {
        /// The calendar red at full strength: a selected pill, the Add button.
        case red
        /// Any clearly red pixel, a dimmed red fill included.
        case anyRed
        /// The system accent blue of AppKit controls.
        case blue

        func matches(_ r: Double, _ g: Double, _ b: Double) -> Bool {
            switch self {
            case .red: r > 0.75 && g < 0.4 && b < 0.4
            case .anyRed: r > 0.2 && r > 2.2 * g && r > 2.2 * b
            case .blue: b > 0.55 && r < 0.35 && b - g > 0.25
            }
        }
    }

    private func pixels(in rect: CGRect) -> [(x: Int, r: Double, g: Double, b: Double)] {
        let x0 = max(0, Int(rect.minX * scale)), x1 = min(width, Int(rect.maxX * scale))
        let y0 = max(0, Int(rect.minY * scale)), y1 = min(height, Int(rect.maxY * scale))
        var out: [(Int, Double, Double, Double)] = []
        guard x0 < x1, y0 < y1 else { return [] }
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * width + x) * 4
                out.append((x, Double(data[i]) / 255, Double(data[i + 1]) / 255, Double(data[i + 2]) / 255))
            }
        }
        return out
    }

    /// The area of `rect` (points, top-left origin) in `tone`, in square points.
    func area(_ tone: Tone, in rect: CGRect) -> Double {
        let count = pixels(in: rect).filter { tone.matches($0.r, $0.g, $0.b) }.count
        return Double(count) / Double(scale * scale)
    }

    /// The mean x (points) of the `tone` pixels in `rect`; nil when there are none.
    func centreX(_ tone: Tone, in rect: CGRect) -> Double? {
        let xs = pixels(in: rect).filter { tone.matches($0.r, $0.g, $0.b) }.map(\.x)
        guard !xs.isEmpty else { return nil }
        return Double(xs.reduce(0, +)) / Double(xs.count) / Double(scale)
    }
}

@MainActor
enum RenderCapture {
    /// A view drawn through a hosting view (AppKit-backed controls draw for real), framed as the
    /// other renders are; written as `name` when OVERHEAD_RENDER_DIR is set.
    static func hosted(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws -> RenderPixels {
        let framed = view
            .frame(width: width, height: height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: framed)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(x: 0, y: 0, width: width + 32, height: height + 32)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = CalendarModuleRenderTests.folder {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: dir.appendingPathComponent(name))
        }
        return try RenderPixels(try #require(rep.cgImage), pointWidth: width + 32)
    }
}
