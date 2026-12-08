import Foundation

/// Where a key step lands: the next point of the step's grid in its direction, clamped to
/// 0...1. A level within `tolerance` of a grid point counts as that point (a device may keep
/// 0.0624 for 0.0625); a level the slider left between grid points moves to the nearest one
/// ahead.
enum LevelStep {
    /// A fraction of one step.
    static let tolerance = 0.05

    static func next(from value: Double, by step: Double) -> Double {
        guard step != 0 else { return value }
        let size = abs(step)
        let position = value / size
        let nearest = position.rounded()
        let index: Double = if abs(position - nearest) <= tolerance {
            nearest + (step > 0 ? 1 : -1)
        } else {
            step > 0 ? position.rounded(.down) + 1 : position.rounded(.up) - 1
        }
        return min(max(index * size, 0), 1)
    }
}

/// Applies a key's action to the default output or the built-in display and answers the
/// level to show at once (also at the end of the range, where nothing changes). Every press
/// steps from a fresh read of the device it acts on: no remembered target ever outranks the
/// hardware, and the grid tolerance covers a device that settles just off
/// the grid.
@MainActor
final class LevelApplier {
    private let volume: VolumeSource
    private let brightness: BrightnessSource

    init(volume: VolumeSource, brightness: BrightnessSource) {
        self.volume = volume
        self.brightness = brightness
    }

    func capabilities(trusted: Bool) -> KeyCapabilities {
        KeyCapabilities(trusted: trusted, volume: volume.canSetVolume, mute: volume.canSetMute, brightness: brightness.canSet)
    }

    /// nil when the change could not be made: nothing to show.
    func apply(_ action: LevelAction) -> LevelItem? {
        switch action {
        case .volume(let step):
            // A volume key while muted unmutes, as macOS does (after the level is set). The
            // source steps from its own read right before the write.
            guard let device = volume.outputDevice(), let applied = volume.step(by: step, on: device) else { return nil }
            return LevelItem(kind: .volume, value: applied.value, muted: applied.muted)
        case .toggleMute:
            // Only the mute property is written; the level read is just what the strip shows.
            guard let device = volume.outputDevice(), let now = volume.reading(of: device),
                  volume.setMuted(!now.muted, on: device)
            else { return nil }
            return LevelItem(kind: .volume, value: now.value, muted: !now.muted)
        case .brightness(let step):
            guard let now = brightness.read() else { return nil }
            let target = LevelStep.next(from: now, by: step)
            guard brightness.set(target) else { return nil }
            return LevelItem(kind: .brightness, value: target, muted: false)
        }
    }
}

/// Tells our own volume changes from outside ones: the HAL reports both, a moment later. A
/// listener event within `window` of our last change is ours (the strip already shows it);
/// the slider, AirPods or another app change it outside that window.
struct OwnChangeFilter {
    let window: TimeInterval
    private var lastApplied: TimeInterval?

    init(window: TimeInterval = 0.5) {
        self.window = window
    }

    mutating func applied(at now: TimeInterval) {
        lastApplied = now
    }

    func isOwn(at now: TimeInterval) -> Bool {
        guard let lastApplied else { return false }
        return now - lastApplied <= window + 1e-9
    }
}
