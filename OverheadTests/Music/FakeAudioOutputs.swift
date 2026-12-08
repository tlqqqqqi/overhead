import Testing
@testable import Overhead

/// Output devices the test sets up; records what was selected.
@MainActor
final class FakeAudioOutputs: AudioOutputs {
    var list: [AudioOutputDevice] = []
    var current: AudioOutputDevice.ID?
    var refuses = false
    private(set) var selected: [AudioOutputDevice.ID] = []

    init(_ list: [AudioOutputDevice] = [], current: AudioOutputDevice.ID? = nil) {
        self.list = list
        self.current = current
    }

    func devices() -> [AudioOutputDevice] { list }
    func defaultDevice() -> AudioOutputDevice.ID? { current }

    func setDefault(_ id: AudioOutputDevice.ID) -> Bool {
        selected.append(id)
        guard !refuses else { return false }
        current = id
        return true
    }
}
