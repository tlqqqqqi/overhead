import Testing
@testable import Overhead

/// The timer lives on Home only: no tab of its own, one Home widget.
@MainActor
struct TimerHomeOnlyTests {
    @Test func theTimerHasNoTabAndOneHomeWidget() {
        let module = TimerModule()
        #expect(module.section == nil)
        #expect(module.widgets.map(\.id) == ["timer"])
    }
}
