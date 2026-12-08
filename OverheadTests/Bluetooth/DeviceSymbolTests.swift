import AppKit
import Testing
@testable import Overhead

struct DeviceSymbolTests {
    private func symbol(_ product: Int?, vendor: Int? = 0x004C, minor: String? = nil) -> String {
        DeviceSymbol.name(vendorID: vendor, productID: product, minorType: minor)
    }

    @Test func appleProductIdsMapToTheirModels() {
        #expect(symbol(0x2002) == "airpods")
        #expect(symbol(0x200F) == "airpods")
        #expect(symbol(0x2013) == "airpods.gen3")
        #expect(symbol(0x201B) == "airpods.gen4")
        #expect(symbol(0x200E) == "airpods.pro")
        #expect(symbol(0x2014) == "airpods.pro")
        #expect(symbol(0x2024) == "airpods.pro")
        #expect(symbol(0x2027) == "airpods.pro")
        #expect(symbol(0x200A) == "airpods.max")
        #expect(symbol(0x201F) == "airpods.max")
        #expect(symbol(0x2010) == "beats.earphones")
        #expect(symbol(0x200B) == "beats.powerbeats.pro")
        #expect(symbol(0x2011) == "beats.studiobuds")
        #expect(symbol(0x2017) == "beats.headphones")
    }

    @Test func otherVendorsAndUnknownIdsFallBackToTheDeviceClass() {
        #expect(symbol(0x2014, vendor: 0x046D, minor: "Mouse") == "computermouse")
        #expect(symbol(0x7777, minor: "Headphones") == "headphones")
        #expect(symbol(nil, vendor: nil, minor: "Keyboard") == "keyboard")
        #expect(symbol(nil, vendor: nil, minor: "Headset") == "headphones")
    }

    @Test func anUnknownDeviceGetsTheGenericSymbol() {
        #expect(symbol(nil, vendor: nil, minor: nil) == DeviceSymbol.generic)
        #expect(symbol(0x1234, vendor: 0x0001, minor: "Toaster") == DeviceSymbol.generic)
    }

    /// Every name the map can return draws on this macOS.
    @Test func everySymbolExists() {
        for name in DeviceSymbol.allNames {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }
}
