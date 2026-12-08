import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Synthetic fixtures in the confirmed shape; names are made up.
enum FocusFixtures {
    static let configurations = Data("""
    {"data":[{"modeConfigurations":{
      "com.apple.focus.work":{"mode":{"name":"Desk Hours","tintColorName":"systemTealColor",
        "identifier":"x1","semanticType":1,"symbolImageName":"briefcase.fill",
        "modeIdentifier":"com.apple.focus.work","visibility":0},"triggers":{},"configuration":{}},
      "com.apple.donotdisturb.mode.default":{"mode":{"name":"Quiet","identifier":"x2",
        "semanticType":0,"modeIdentifier":"com.apple.donotdisturb.mode.default"}},
      "custom.one":{"mode":{"name":"Painting","tintColorName":"orange","modeIdentifier":"custom.one"}}
    }}]}
    """.utf8)

    static func assertions(_ modes: [(String, Double)]) -> Data {
        let records = modes.map { mode, start in
            """
            {"assertionUUID":"u","assertionSource":{"assertionClientIdentifier":"c"},
             "assertionStartDateTimestamp":\(start),
             "assertionDetails":{"assertionDetailsIdentifier":"d","assertionDetailsModeIdentifier":"\(mode)",
               "assertionDetailsLifetime":{},"assertionDetailsReason":"r"}}
            """
        }.joined(separator: ",")
        let list = modes.isEmpty ? "" : "\"storeAssertionRecords\":[\(records)],"
        return Data("""
        {"header":{"version":1,"timestamp":1},"data":[{\(list)"storeInvalidationRecords":[]}]}
        """.utf8)
    }
}

struct FocusStoreTests {
    @Test func theNewestAssertionGivesTheActiveModeWithItsNameSymbolAndColour() throws {
        let assertions = FocusFixtures.assertions([
            ("com.apple.donotdisturb.mode.default", 100), ("com.apple.focus.work", 200),
        ])
        let mode = try #require(FocusStore.activeMode(assertions: assertions, configurations: FocusFixtures.configurations))
        #expect(mode == FocusMode(id: "com.apple.focus.work", name: "Desk Hours", symbol: "briefcase.fill", colour: .teal))
    }

    @Test func aBuiltInModeWithoutStoredSymbolOrColourUsesItsOwn() throws {
        let assertions = FocusFixtures.assertions([("com.apple.donotdisturb.mode.default", 1)])
        let mode = try #require(FocusStore.activeMode(assertions: assertions, configurations: FocusFixtures.configurations))
        #expect(mode.symbol == "moon.fill")
        #expect(mode.colour == .indigo)
        #expect(mode.name == "Quiet")
    }

    @Test func aCustomModeWithoutSymbolFallsBackToTheMoonAndReadsPlainColourNames() throws {
        let assertions = FocusFixtures.assertions([("custom.one", 1)])
        let mode = try #require(FocusStore.activeMode(assertions: assertions, configurations: FocusFixtures.configurations))
        #expect(mode.symbol == "moon.fill")
        #expect(mode.colour == .orange)
    }

    @Test func noAssertionRecordsMeansNoFocus() {
        #expect(FocusStore.activeMode(assertions: FocusFixtures.assertions([]), configurations: FocusFixtures.configurations) == nil)
    }

    @Test func anUnknownShapeGivesNil() {
        let junk: [Data] = [Data(), Data("[]".utf8), Data("{\"data\":{}}".utf8), Data("{\"data\":[{\"storeAssertionRecords\":[{\"x\":1}]}]}".utf8)]
        for data in junk {
            #expect(FocusStore.activeMode(assertions: data, configurations: FocusFixtures.configurations) == nil)
            #expect(FocusStore.activeMode(assertions: FocusFixtures.assertions([("custom.one", 1)]), configurations: data) == nil)
        }
    }

    @Test func anActiveModeMissingFromTheConfigurationsGivesNil() {
        #expect(FocusStore.activeMode(assertions: FocusFixtures.assertions([("gone", 1)]), configurations: FocusFixtures.configurations) == nil)
    }
}
