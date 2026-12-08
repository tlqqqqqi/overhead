import AVFoundation
import Foundation

/// A sound file that loops until stopped. A fake in tests.
@MainActor
protocol LoopingPlaying: AnyObject {
    func play() -> Bool
    func stop()
}

/// The end-of-timer alarm: the iPhone ringtone "Apex", looped seamlessly like an incoming call,
/// read from the system at run time. When the file is missing or will not play (a future macOS
/// may move it), the Hero rhythm rings instead, so the alarm always sounds. The module stops it
/// on dismiss or at `TimerModule.alarmLimit`.
@MainActor
final class RingtoneAlarm: TimerSoundPlaying {
    static let apex = URL(fileURLWithPath:
        "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/Ringtones/Apex.m4r")

    private let url: URL
    private let load: @MainActor (URL) -> LoopingPlaying?
    private let fallback: TimerSoundPlaying
    private var loop: LoopingPlaying?

    init(url: URL = RingtoneAlarm.apex,
         load: @escaping @MainActor (URL) -> LoopingPlaying? = AudioFileLoop.load,
         fallback: TimerSoundPlaying = SystemSound()) {
        self.url = url
        self.load = load
        self.fallback = fallback
    }

    func startAlarm() {
        stopAlarm()
        if let loop = load(url), loop.play() {
            self.loop = loop
        } else {
            fallback.startAlarm()
        }
    }

    func stopAlarm() {
        loop?.stop()
        loop = nil
        fallback.stopAlarm()
    }
}

/// `AVAudioPlayer` looping forever at full player volume; the system volume is untouched.
@MainActor
final class AudioFileLoop: LoopingPlaying {
    private let player: AVAudioPlayer

    private init(player: AVAudioPlayer) { self.player = player }

    static func load(_ url: URL) -> LoopingPlaying? {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.numberOfLoops = -1
        player.volume = 1.0
        guard player.prepareToPlay() else { return nil }
        return AudioFileLoop(player: player)
    }

    func play() -> Bool { player.play() }

    func stop() {
        player.stop()
        player.currentTime = 0
    }
}
