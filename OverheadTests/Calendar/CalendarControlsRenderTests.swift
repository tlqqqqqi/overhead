import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// The sheet's and the expanded view's controls are red and white: the selection pill of a
/// segmented control sits under the chosen segment in calendar red, the Add / Save button is
/// red even while disabled, and no system-accent blue is left. Measured on the renders.
@MainActor
struct CalendarControlsRenderTests {
    private static let size = CalendarModuleRenderTests.content
    /// Regions in points of the framed render (16 pt padding around the content).
    private static let header = CGRect(x: 0, y: 10, width: size.width + 32, height: 40)
    private static let kindSwitch = CGRect(x: 0, y: 10, width: 200, height: 40)
    private static let dateSegments = CGRect(x: 260, y: 10, width: size.width + 32 - 260, height: 40)
    private static let bottom = CGRect(x: 0, y: size.height - 30, width: size.width + 32, height: 46)

    private func composing(_ kind: NewItemKind = .event, title: String = "") async -> CalendarModule {
        let (module, shell) = await NewItemFixture.module(await NewItemFixture.source())
        #expect(module.beginNewItem(kind))
        await module.settle()
        module.newItemDraft?.title = title
        _ = shell
        return module
    }

    private func sheet(_ module: CalendarModule, _ name: String) throws -> RenderPixels {
        try RenderCapture.hosted(CalendarSectionView(module: module), width: Self.size.width, height: Self.size.height,
                                 name: "controls-\(name)")
    }

    private func expectNoBlue(_ pixels: RenderPixels, _ regions: CGRect...) {
        for region in regions { #expect(pixels.area(.blue, in: region) < 4, "blue in \(region)") }
    }

    @Test func eachDateSegmentCarriesTheRedPillAndNoneWhenTheDateMatchesNone() async throws {
        var centres: [Double] = []
        for (chip, name) in [(DayChip.today, "1-today"), (.tomorrow, "2-tomorrow"), (.nextWeek, "3-next-week")] {
            let module = await composing(title: "Design review")
            module.chooseDay(chip)
            #expect(module.selectedNewItemChip == chip)
            let pixels = try sheet(module, "\(name).png")
            #expect(pixels.area(.red, in: Self.dateSegments) > 600, "\(chip) pill")
            #expect(pixels.area(.red, in: Self.kindSwitch) > 600, "Event pill")
            expectNoBlue(pixels, Self.header, Self.bottom)
            centres.append(try #require(pixels.centreX(.red, in: Self.dateSegments)))
        }
        #expect(centres == centres.sorted(), "the pill moves right with each later segment: \(centres)")

        let none = await composing(title: "Design review")
        let start = try #require(none.newItemDraft?.start)
        none.newItemDraft?.start = start.addingTimeInterval(3 * 86_400)
        #expect(none.selectedNewItemChip == nil)
        let pixels = try sheet(none, "4-no-segment.png")
        #expect(pixels.area(.red, in: Self.dateSegments) < 40)
        #expect(pixels.area(.red, in: Self.kindSwitch) > 600)
    }

    @Test func addStaysAVisibleRedButtonWhileDisabled() async throws {
        let empty = await composing()
        #expect(!empty.canAddNewItem)
        let disabled = try sheet(empty, "5-add-disabled.png")
        #expect(disabled.area(.anyRed, in: Self.bottom) > 600)
        expectNoBlue(disabled, Self.header, Self.bottom)

        let ready = await composing(title: "Design review")
        let enabled = try sheet(ready, "6-add-enabled.png")
        #expect(enabled.area(.red, in: Self.bottom) > 600)
    }

    @Test func taskModeAndTheEditSheetAreRedAndWhite() async throws {
        let task = await composing(.task, title: "Pay rent")
        task.newItemDraft?.taskHasTime = true
        let pixels = try sheet(task, "7-task-timed.png")
        #expect(pixels.area(.red, in: Self.kindSwitch) > 600, "Task pill")
        expectNoBlue(pixels, CGRect(x: 0, y: 0, width: 320, height: Self.size.height + 32), Self.bottom)

        let rig = await EditFixture.rig()
        #expect(rig.module.beginEdit(try EditFixture.subject(rig.module, "Standup")))
        await rig.module.settle()
        let edit = try sheet(rig.module, "8-edit-save.png")
        #expect(edit.area(.red, in: Self.bottom) > 600, "Save")
        expectNoBlue(edit, Self.header, Self.bottom)
    }

    @Test func theExpandedListSwitchSlidesItsRedPillBetweenDayAndNoDate() async throws {
        let (module, _) = CalendarFixture.module(await CalendarFixture.source())
        module.visibilityChanged(.full)
        await module.settle()
        module.setExpanded(true)
        let width = CalendarExpandedRenderTests.width, height = CalendarExpandedRenderTests.height
        let header = CGRect(x: 380, y: 66, width: width + 32 - 380, height: 38)

        let day = try RenderCapture.hosted(CalendarExpandedView(module: module, scrolls: false), width: width,
                                           height: height, name: "controls-9-expanded-day.png")
        module.showList(.noDate)
        await module.settle()
        let noDate = try RenderCapture.hosted(CalendarExpandedView(module: module, scrolls: false), width: width,
                                              height: height, name: "controls-10-expanded-no-date.png")
        for pixels in [day, noDate] {
            #expect(pixels.area(.red, in: header) > 600)
            expectNoBlue(pixels, header)
        }
        let dayX = try #require(day.centreX(.red, in: header))
        let noDateX = try #require(noDate.centreX(.red, in: header))
        #expect(dayX < noDateX)
    }
}
