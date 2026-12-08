import Foundation
import Testing
@testable import Overhead

@MainActor
struct OutputDeviceTests {
    private static var keep: [AnyObject] = []
    private let speakers = AudioOutputDevice(id: 10, name: "MacBook Air Speakers", kind: .builtIn)
    private let headphones = AudioOutputDevice(id: 20, name: "Headphones", kind: .bluetooth)
    private let tv = AudioOutputDevice(id: 30, name: "Living Room", kind: .airPlay)

    private func make() -> (MusicModule, FakeAudioOutputs) {
        let outputs = FakeAudioOutputs([speakers, headphones, tv], current: 10)
        let module = MusicModule(source: FakeNowPlayingSource(), outputs: outputs)
        Self.keep.append(module)
        module.attach(ContextSpy().context)
        return (module, outputs)
    }

    @Test func theOutputButtonListsTheDevicesAndMarksTheCurrentOne() {
        let (module, _) = make()
        module.model.showDevices()
        #expect(module.model.mode == .devices)
        #expect(module.model.devices == [speakers, headphones, tv])
        #expect(module.model.currentDevice == 10)
    }

    @Test func pickingADeviceSwitchesTheOutputAndReturnsToTheControls() {
        let (module, outputs) = make()
        module.model.showDevices()
        module.model.selectDevice(20)
        #expect(outputs.selected == [20])
        #expect(outputs.current == 20)
        #expect(module.model.currentDevice == 20)
        #expect(module.model.currentDeviceKind == .bluetooth)
        #expect(module.model.mode == .controls)
    }

    @Test func backReturnsWithoutSwitching() {
        let (module, outputs) = make()
        module.model.showDevices()
        module.model.showControls()
        #expect(module.model.mode == .controls)
        #expect(outputs.selected.isEmpty)
    }

    @Test func aRefusedSwitchKeepsTheOldOutput() {
        let (module, outputs) = make()
        outputs.refuses = true
        module.model.showDevices()
        module.model.selectDevice(30)
        #expect(module.model.currentDevice == 10)
        #expect(module.model.mode == .controls)
    }

    @Test func theListIsReadAgainEachTimeItOpens() {
        let (module, outputs) = make()
        module.model.showDevices()
        module.model.showControls()
        outputs.list = [speakers]
        outputs.current = 10
        module.model.showDevices()
        #expect(module.model.devices == [speakers])
    }

    @Test func theButtonShowsTheCurrentOutputOnceTheWidgetIsShown() {
        let (module, outputs) = make()
        outputs.current = 20
        module.visibilityChanged(.glance)
        #expect(module.model.currentDeviceKind == .bluetooth)
        #expect(AudioOutputDevice.Kind.bluetooth.symbol == "headphones")
    }

    @Test func closingThePanelLeavesTheDeviceList() {
        let (module, _) = make()
        module.visibilityChanged(.glance)
        module.model.showDevices()
        module.visibilityChanged(.hidden)
        #expect(module.model.mode == .controls)
    }
}

/// The real CoreAudio boundary, read only: it never changes the Mac's output.
@MainActor
struct CoreAudioOutputsTests {
    @Test func listedDevicesHaveNamesAndTheDefaultIsOneOfThem() {
        let outputs = CoreAudioOutputs()
        let devices = outputs.devices()
        #expect(devices.allSatisfy { !$0.name.isEmpty })
        #expect(Set(devices.map(\.id)).count == devices.count)
        if let current = outputs.defaultDevice(), !devices.isEmpty {
            #expect(devices.contains { $0.id == current })
        }
    }
}
