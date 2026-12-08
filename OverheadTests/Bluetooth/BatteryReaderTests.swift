import Foundation
import Testing
@testable import Overhead

/// `system_profiler SPBluetoothDataType -json` as macOS 26 prints it (synthetic names and
/// addresses; levels carry a no-break space before the percent sign).
let syntheticProfile = """
{
  "SPBluetoothDataType" : [
    {
      "controller_properties" : { "controller_address" : "00:00:00:00:00:01", "controller_state" : "attrib_on" },
      "device_connected" : [
        {
          "Test Buds" : {
            "device_address" : "AA:BB:CC:00:00:01",
            "device_batteryLevelCase" : "100\\u00a0%",
            "device_batteryLevelLeft" : "84\\u00a0%",
            "device_batteryLevelRight" : "87%",
            "device_minorType" : "Headphones",
            "device_productID" : "0x2014",
            "device_vendorID" : "0x004C"
          }
        },
        {
          "Test Mouse" : {
            "device_address" : "AA:BB:CC:00:00:02",
            "device_batteryLevelMain" : "41 %",
            "device_minorType" : "Mouse",
            "device_productID" : "0xB034",
            "device_vendorID" : "0x046D"
          }
        },
        {
          "Test Speaker" : {
            "device_address" : "AA:BB:CC:00:00:03",
            "device_minorType" : "Loudspeaker"
          }
        }
      ],
      "device_not_connected" : [
        { "Old Keyboard" : { "device_address" : "AA:BB:CC:00:00:04", "device_minorType" : "Keyboard" } }
      ]
    }
  ]
}
"""

struct BatteryReaderTests {
    private func devices() throws -> [BluetoothDeviceInfo] {
        try BluetoothProfile.parse(Data(syntheticProfile.utf8))
    }

    @Test func readsOnlyConnectedDevicesWithTheirFields() throws {
        let all = try devices()
        #expect(all.map(\.name) == ["Test Buds", "Test Mouse", "Test Speaker"])
        let buds = all[0]
        #expect(buds.address == BluetoothAddress("aa-bb-cc-00-00-01"))
        #expect(buds.vendorID == 0x004C)
        #expect(buds.productID == 0x2014)
        #expect(buds.minorType == "Headphones")
    }

    @Test func budsGiveLeftRightAndCase() throws {
        let buds = try devices()[0].battery
        #expect(buds == BluetoothBattery(left: 84, right: 87, caseLevel: 100, main: nil))
    }

    @Test func aSingleBatteryDeviceGivesItsMainLevel() throws {
        #expect(try devices()[1].battery == BluetoothBattery(main: 41))
    }

    @Test func aDeviceWithoutLevelsHasAnEmptyBattery() throws {
        let speaker = try devices()[2].battery
        #expect(speaker.isEmpty)
        #expect(speaker.ring == nil)
    }

    @Test func theRingIsTheLowerBudElseTheSingleLevel() {
        #expect(BluetoothBattery(left: 84, right: 87, caseLevel: 100).ring == 0.84)
        #expect(BluetoothBattery(left: 90, right: 12).ring == 0.12)
        #expect(BluetoothBattery(right: 55).ring == 0.55)
        #expect(BluetoothBattery(main: 41).ring == 0.41)
        // The case alone is not a ring (Case level only in a later panel notice).
        #expect(BluetoothBattery(caseLevel: 80).ring == nil)
    }

    @Test func malformedOutputThrowsAndEmptyOutputIsNoDevices() throws {
        #expect(throws: (any Error).self) { try BluetoothProfile.parse(Data("not json".utf8)) }
        #expect(try BluetoothProfile.parse(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8)).isEmpty)
    }

    @Test func addressesMatchWhateverTheirSpelling() {
        #expect(BluetoothAddress("aa-bb-cc-dd-00-01") == BluetoothAddress("AA:BB:CC:DD:00:01"))
        #expect(BluetoothAddress("aa-bb-cc-dd-00-01") != BluetoothAddress("AA:BB:CC:DD:00:02"))
    }

    /// The real command on this Mac: it runs, exits and parses (whatever is connected).
    @MainActor @Test(.timeLimit(.minutes(1))) func theSystemProfilerReaderParsesTheRealOutput() async throws {
        let reader = SystemProfilerBatteryReader()
        let data = try await reader.rawOutput()
        _ = try BluetoothProfile.parse(data)
    }
}
