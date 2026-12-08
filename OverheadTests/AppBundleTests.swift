import Foundation
import Testing

/// The tests run hosted in the built app, so `Bundle.main` is Overhead.app itself.
struct AppBundleTests {
    @Test func appIsAnAgentAppWithNoDockIcon() {
        let isAgent = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool
        #expect(isAgent == true)
    }
}

/// IOBluetooth needs the Bluetooth usage string, or macOS stops the app at first use.
struct BluetoothUsageTests {
    @Test func theAppExplainsItsBluetoothUse() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") as? String
        #expect(text?.isEmpty == false)
    }
}
