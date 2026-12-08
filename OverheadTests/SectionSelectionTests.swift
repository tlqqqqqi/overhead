import Testing
@testable import Overhead

private let all: [SectionID] = [.music, .agents, .system, .timer]

struct SectionSelectionTests {
    @Test func startsOnTheFirstSection() {
        let selection = SectionSelection(sections: all)
        #expect(selection.selected == .music)
        #expect(!selection.isDetailOpen)
    }

    @Test func selectingLaterMovesForwardAndEarlierMovesBack() {
        var selection = SectionSelection(sections: all)
        selection.select(.system)
        #expect(selection.selected == .system)
        #expect(selection.direction == .forward)
        selection.select(.agents)
        #expect(selection.direction == .backward)
    }

    @Test func selectingAMissingSectionIsIgnored() {
        var selection = SectionSelection(sections: [.music, .timer])
        selection.select(.agents)
        #expect(selection.selected == .music)
    }

    @Test func switchingSectionsClosesTheDetailLayer() {
        var selection = SectionSelection(sections: all)
        selection.openDetail()
        selection.select(.timer)
        #expect(!selection.isDetailOpen)
    }

    // MARK: Sections coming and going

    @Test func theSelectedSectionGoingAwaySelectsTheOneThatTookItsPlace() {
        var selection = SectionSelection(sections: all)
        selection.select(.agents)
        selection.sectionsChanged([.music, .system, .timer])
        #expect(selection.selected == .system)
    }

    @Test func theLastSectionGoingAwaySelectsTheNewLast() {
        var selection = SectionSelection(sections: all)
        selection.select(.timer)
        selection.sectionsChanged([.music, .agents, .system])
        #expect(selection.selected == .system)
    }

    @Test func anotherSectionGoingAwayKeepsTheSelection() {
        var selection = SectionSelection(sections: all)
        selection.select(.system)
        selection.sectionsChanged([.music, .system, .timer])
        #expect(selection.selected == .system)
    }

    @Test func noSectionsMeansNoSelection() {
        var selection = SectionSelection(sections: all)
        selection.sectionsChanged([])
        #expect(selection.selected == nil)
        selection.sectionsChanged([.timer])
        #expect(selection.selected == .timer)
    }

    // MARK: Every open starts on the first section

    @Test func afterTheCloseAnimationTheSelectionResetsWithoutAnimation() {
        var selection = SectionSelection(sections: all)
        selection.select(.timer)
        selection.openDetail()
        selection.shellClosed()
        // Still showing the old section while the shape closes.
        #expect(selection.selected == .timer)
        selection.closeAnimationFinished()
        #expect(selection.selected == .music)
        #expect(!selection.isDetailOpen)
        #expect(selection.direction == .none)
    }

    @Test func reopeningDuringTheCloseAnimationStillStartsOnTheFirstSection() {
        var selection = SectionSelection(sections: all)
        selection.select(.system)
        selection.shellClosed()
        selection.shellOpened()
        #expect(selection.selected == .music)
        #expect(selection.direction == .none)
        // The late end of the cancelled close animation changes nothing.
        selection.select(.agents)
        selection.closeAnimationFinished()
        #expect(selection.selected == .agents)
    }

    @Test func staysWhereItIsWhileOpen() {
        var selection = SectionSelection(sections: all)
        selection.shellOpened()
        selection.select(.timer)
        selection.closeAnimationFinished()   // a stray call without a close
        #expect(selection.selected == .timer)
    }
}
