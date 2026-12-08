import AppKit
import Foundation

/// A repeating one-second beat while the timer runs. A fake in tests.
@MainActor
protocol TimerTicking: AnyObject {
    func start(_ action: @escaping @MainActor () -> Void)
    func stop()
}

/// The end-of-timer alarm: a sound that repeats until stopped. A fake in tests.
@MainActor
protocol TimerSoundPlaying: AnyObject {
    func startAlarm()
    func stopAlarm()
}

@MainActor
final class SystemTicker: TimerTicking {
    private var timer: Timer?

    func start(_ action: @escaping @MainActor () -> Void) {
        stop()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Plays `AlarmPattern` with the system sound "Hero": three strikes, a pause, repeat.
@MainActor
final class SystemSound: TimerSoundPlaying {
    private let pattern = AlarmPattern()
    private var timer: Timer?
    private var startedAt = Date()
    private var last: TimeInterval = -1
    private var playing: [NSSound] = []

    func startAlarm() {
        stopAlarm()
        startedAt = Date()
        last = -1
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        step()
    }

    func stopAlarm() {
        timer?.invalidate()
        timer = nil
        playing.forEach { _ = $0.stop() }
        playing = []
    }

    private func step() {
        let elapsed = Date().timeIntervalSince(startedAt)
        if pattern.isOver(at: elapsed) { stopAlarm(); return }
        if pattern.playsBeat(after: last, upTo: elapsed),
           let sound = NSSound(named: "Hero")?.copy() as? NSSound {
            // A fresh copy per beat, so a strike does not cut off the previous one.
            _ = sound.play()
            playing = playing.filter(\.isPlaying) + [sound]
        }
        last = elapsed
    }
}
