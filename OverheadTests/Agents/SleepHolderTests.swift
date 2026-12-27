import Foundation
import Testing
@testable import Overhead

@MainActor
private final class FakeMac {
    var log: [String] = []
    var isLidClosed = false
    var hasExternalDisplay = false
    var switchWorks = true
    var clearWorks = true
    var idleWorks = true
    var isScreenOn = true
    var watchdogStarts = true
    var watchdogAlive = true
    var slept: TimeInterval = 0
    var lastSleepReason: String?
    var withoutInput: TimeInterval = 0
    var displayHeld = false
    var now: TimeInterval = 0
    var owesClear = false

    var services: SleepHolder.Services {
        SleepHolder.Services(
            holdIdleSleep: { [self] in log.append("idle+"); return idleWorks },
            renewIdleSleep: { [self] in idleWorks },
            releaseIdleSleep: { [self] in log.append("idle-") },
            setLidSwitch: { [self] on in
                log.append(on ? "lid+" : "lid-")
                return on ? switchWorks : clearWorks
            },
            startWatchdog: { [self] in
                log.append("watchdog+")
                watchdogAlive = watchdogStarts
                return watchdogStarts
            },
            beat: { [self] in watchdogAlive },
            endWatchdog: { [self] isClear in log.append(isClear ? "watchdog-" : "watchdog clears") },
            isLidClosed: { [self] in isLidClosed },
            hasExternalDisplay: { [self] in hasExternalDisplay },
            isBuiltInScreenOn: { [self] in isScreenOn },
            turnScreenOff: { [self] in log.append("screen-"); isScreenOn = false },
            timeAsleep: { [self] in slept },
            lastSleepReason: { [self] in lastSleepReason },
            timeWithoutInput: { [self] in withoutInput },
            isDisplayHeld: { [self] in displayHeld },
            now: { [self] in now },
            owesClear: owesClear)
    }
}

@MainActor
struct SleepHolderTests {
    private let mac = FakeMac()

    @Test func aHoldStartsTheWatchdogBeforeTheSwitch() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        #expect(mac.log == ["idle+", "watchdog+", "lid+"])
        #expect(holder.lid == .covered)
        holder.set(true)
        #expect(mac.log.count == 3)
    }

    /// The switch goes first: with the lid closed the Mac may sleep between the steps.
    @Test func aReleaseClearsTheSwitchOnceThenTheRest() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.log = []
        holder.set(false)
        holder.set(false)
        holder.tick()
        #expect(mac.log == ["lid-", "watchdog-", "idle-"])
        #expect(holder.lid == .off)
    }

    @Test func withoutAWatchdogTheSwitchStaysAlone() {
        mac.watchdogStarts = false
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        #expect(mac.log == ["idle+", "watchdog+"])
        #expect(holder.lid == .openOnly)
        mac.log = []
        holder.set(false)
        #expect(mac.log == ["idle-"])
    }

    @Test func aMacThatRefusesTheSwitchStillHoldsWithTheLidOpen() {
        mac.switchWorks = false
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        #expect(holder.lid == .openOnly)
        #expect(mac.log == ["idle+", "watchdog+", "lid+", "lid-", "watchdog-"])
    }

    @Test func everyTickSetsTheSwitchAgain() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.log = []
        holder.tick()
        #expect(mac.log == ["lid+"])
    }

    @Test func aDeadWatchdogIsReplaced() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.log = []
        mac.watchdogAlive = false
        holder.tick()
        #expect(mac.log == ["watchdog-", "watchdog+", "lid+"])
        #expect(holder.lid == .covered)
    }

    @Test func aDeadWatchdogThatCannotBeReplacedClearsTheSwitch() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.log = []
        mac.watchdogAlive = false
        mac.watchdogStarts = false
        holder.tick()
        #expect(mac.log == ["watchdog-", "watchdog+", "lid-"])
        #expect(holder.lid == .openOnly)
    }

    @Test func aWatchdogThatKeepsDyingEndsTheClaim() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        for _ in 0..<4 {
            #expect(holder.lid == .covered)
            mac.watchdogAlive = false
            holder.tick()
        }
        #expect(holder.lid == .openOnly)
        #expect(mac.log.last == "lid-")
    }

    @Test func aRefusedClearIsLeftToTheWatchdog() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.log = []
        mac.clearWorks = false
        holder.set(false)
        #expect(mac.log == ["lid-", "watchdog clears", "idle-"])
    }

    /// Nobody else is left to do it, so the holder goes on after the release until it works.
    @Test func aRefusedClearWithoutAWatchdogIsTriedAgain() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.watchdogAlive = false
        mac.watchdogStarts = false
        mac.clearWorks = false
        holder.tick()
        holder.set(false)
        mac.log = []
        holder.tick()
        mac.clearWorks = true
        holder.tick(); holder.tick()
        #expect(mac.log == ["lid-", "lid-"])
    }

    @Test func aRefusedClearWithTheWatchdogJustDeadIsTriedAgain() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.watchdogAlive = false
        mac.clearWorks = false
        holder.set(false)
        mac.log = []
        mac.clearWorks = true
        holder.tick(); holder.tick()
        #expect(mac.log == ["lid-"])
    }

    /// Overhead quits: its last chance, whatever the hold was.
    @Test func aClearStillOwedIsTriedWhenToldToLetGoAgain() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.watchdogAlive = false
        mac.clearWorks = false
        holder.set(false)
        mac.log = []
        mac.clearWorks = true
        holder.set(false); holder.set(false)
        #expect(mac.log == ["lid-"])
    }

    /// The last Overhead left the switch set, and the kernel refused to clear it at launch.
    @Test func aClearOwedSinceTheLaunchIsTriedAgain() {
        mac.owesClear = true
        let holder = SleepHolder(services: mac.services)
        holder.tick(); holder.tick()
        #expect(mac.log == ["lid-"])
    }

    @Test func aRefusedHoldClaimsNothingAndIsTriedAgain() {
        mac.idleWorks = false
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        #expect(holder.lid == .failed)
        #expect(mac.log == ["idle+"])
        mac.idleWorks = true
        holder.tick()
        #expect(holder.lid == .covered)
        mac.idleWorks = false
        holder.tick()
        #expect(holder.lid == .failed)
        #expect(mac.log.suffix(2) == ["lid-", "watchdog-"])
    }

    @Test func aScreenLitBehindTheLidGoesOffAgain() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.isLidClosed = true
        holder.tick()
        mac.isScreenOn = true
        holder.tick()
        #expect(mac.log.count { $0 == "screen-" } == 2)
    }

    @Test func theScreenGoesOffOncePerClosing() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.isLidClosed = true
        holder.tick(); holder.tick()
        #expect(mac.log.count { $0 == "screen-" } == 1)
        mac.isLidClosed = false
        mac.isScreenOn = true
        holder.tick()
        mac.isLidClosed = true
        holder.tick()
        #expect(mac.log.count { $0 == "screen-" } == 2)
    }

    @Test func anExternalDisplayInUseIsNotTurnedOff() {
        let holder = SleepHolder(services: mac.services)
        mac.hasExternalDisplay = true
        holder.set(true)
        mac.isLidClosed = true
        holder.tick()
        #expect(!mac.log.contains("screen-"))
        // Unplugged with the lid still closed: now the built-in screen would light up.
        mac.hasExternalDisplay = false
        holder.tick()
        #expect(mac.log.contains("screen-"))
    }

    @Test func aLidThatPutTheMacToSleepAnywayIsAdmitted() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.isLidClosed = true
        mac.slept = 100
        mac.lastSleepReason = "Clamshell Sleep"
        holder.tick()
        #expect(holder.lid == .openOnly)
        #expect(mac.log.suffix(2) == ["lid-", "watchdog-"])
    }

    private func sleepByTheLid(_ holder: SleepHolder) {
        mac.isLidClosed = true
        mac.slept += 100
        mac.lastSleepReason = "Clamshell Sleep"
        holder.tick()
    }

    /// Another program can make macOS clear the switch: one such sleep must not cost the night.
    @Test func afterASleepByTheLidItIsCoveredAgainOnceOpened() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        sleepByTheLid(holder)
        holder.tick(); holder.tick()
        #expect(holder.lid == .openOnly)
        mac.isLidClosed = false
        holder.tick()
        #expect(holder.lid == .covered)
    }

    /// A Mac that sleeps every time does not obey the switch: no more promises in this hold.
    @Test func aLidThatSleepsEveryTimeIsGivenUp() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        for _ in 0..<3 {
            #expect(holder.lid == .covered)
            sleepByTheLid(holder)
            mac.isLidClosed = false
            mac.now += 60
            holder.tick()
        }
        #expect(holder.lid == .openOnly)
        mac.now += 600
        holder.tick()
        #expect(holder.lid == .openOnly)
        holder.set(false)
        holder.set(true)
        #expect(holder.lid == .covered)
    }

    /// macOS refusing the hold for a moment is no way around the limit.
    @Test func aRefusedHoldDoesNotCoverALidGivenUp() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        for _ in 0..<3 {
            sleepByTheLid(holder)
            mac.isLidClosed = false
            holder.tick()
        }
        mac.idleWorks = false
        holder.tick()
        #expect(holder.lid == .failed)
        mac.idleWorks = true
        holder.tick()
        #expect(holder.lid == .openOnly)
    }

    @Test func aRefusedHoldAfterASleepWaitsForTheLid() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        sleepByTheLid(holder)
        mac.idleWorks = false
        holder.tick()
        mac.idleWorks = true
        holder.tick()
        #expect(holder.lid == .openOnly)
        mac.isLidClosed = false
        holder.tick()
        #expect(holder.lid == .covered)
    }

    @Test func aFailedStartIsTriedAgainEachMinuteWithTheLidOpen() {
        mac.watchdogStarts = false
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.watchdogStarts = true
        mac.now = 59
        holder.tick()
        #expect(holder.lid == .openOnly)
        mac.now = 60
        mac.isLidClosed = true
        holder.tick()
        #expect(holder.lid == .openOnly)
        mac.isLidClosed = false
        holder.tick()
        #expect(holder.lid == .covered)
    }

    @Test func aSleepTheUserAskedForProvesNothing() {
        let holder = SleepHolder(services: mac.services)
        holder.set(true)
        mac.slept = 100
        mac.lastSleepReason = "Software Sleep"
        holder.tick()
        #expect(holder.lid == .covered)
    }

    /// Five minutes without input with the lid open, `also` changing the Mac before the tick.
    private func screenOffs(holding: Bool = true, _ also: (FakeMac) -> Void = { _ in }) -> Int {
        let holder = SleepHolder(services: mac.services)
        holder.set(holding)
        mac.now = 300
        mac.withoutInput = 300
        also(mac)
        holder.tick(); holder.tick()
        return mac.log.count { $0 == "screen-" }
    }

    @Test func anOpenMacLeftAloneGoesDarkOnce() {
        #expect(screenOffs() == 1)
    }

    @Test func anOpenMacInUseStaysLit() {
        #expect(screenOffs { $0.withoutInput = 299 } == 0)
    }

    /// Opening the lid and waking the Mac are use, though no key was pressed.
    @Test func aLidJustOpenedOrAMacJustWokenStaysLit() {
        mac.isLidClosed = true
        #expect(screenOffs { $0.isLidClosed = false } == 0)
        mac.now = 0
        #expect(screenOffs { $0.slept = 100 } == 0)
    }

    @Test func withoutAHoldTheScreenIsLeftToMacOS() {
        #expect(screenOffs(holding: false) == 0)
    }

    @Test func aVideoOrADisplayOnTheDeskKeepsTheScreenOn() {
        #expect(screenOffs { $0.displayHeld = true } == 0)
        mac.displayHeld = false
        mac.now = 0
        #expect(screenOffs { $0.hasExternalDisplay = true } == 0)
    }
}

struct ScreenRestTests {
    /// Each step: seconds without input, whether the display is held, the time.
    private func due(from start: TimeInterval, _ steps: [(TimeInterval, Bool, TimeInterval)]) -> [Bool] {
        var rest = ScreenRest(now: start)
        return steps.map { rest.isDue(withoutInput: $0.0, isDisplayHeld: $0.1, now: $0.2) }
    }

    /// The hold may begin long after the last key: the screen still gets its five minutes.
    @Test func theDelayCountsFromTheHold() {
        #expect(due(from: 1000, [(900, false, 1010), (1190, false, 1300)]) == [false, true])
    }

    @Test func theDelayCountsFromTheEndOfAVideo() {
        #expect(due(from: 0, [(3600, true, 3600), (3605, false, 3605), (3900, false, 3900)]) == [false, false, true])
    }

    @Test func inputStartsANewStretch() {
        #expect(due(from: 0, [(300, false, 300), (305, false, 305), (2, false, 400), (300, false, 698)])
            == [true, false, false, true])
    }
}

struct LidWatchdogTests {
    private func actions(clears: Bool = true, _ events: [(LidWatchdog.Event, TimeInterval)]) -> [LidWatchdog.Action] {
        var dog = LidWatchdog(now: 0)
        return events.map {
            let action = dog.handle($0.0, now: $0.1)
            if action == .clear, clears { dog.cleared() }
            return action
        }
    }

    @Test func aRefusedClearIsAskedForAgain() {
        #expect(actions(clears: false, [(.quiet, 60), (.quiet, 65), (.closed, 66)]) == [.clear, .clear, .clearAndExit])
    }

    @Test func anAppThatDiesHasItsSwitchCleared() {
        #expect(actions([(.beat, 5), (.closed, 6)]) == [.none, .clearAndExit])
    }

    @Test func aCleanReleaseLeavesTheSwitchAlone() {
        #expect(actions([(.done, 5)]) == [.exit])
    }

    /// Once cleared, dying changes nothing.
    @Test func aHungAppLosesTheSwitchAndMayComeBack() {
        #expect(actions([(.quiet, 59), (.quiet, 60), (.quiet, 61), (.beat, 100), (.quiet, 160), (.closed, 161)])
            == [.none, .clear, .none, .none, .clear, .exit])
    }

    /// The real pipe and the real loop, with the switch faked: it refuses twice, then works.
    @Test(arguments: [(true, 0), (false, 3)])
    func theLoopReadsThePipe(_ clean: Bool, _ clears: Int) throws {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer { close(ends[0]) }
        var bytes: [UInt8] = [LidWatchdog.beatByte] + (clean ? [LidWatchdog.doneByte] : [])
        #expect(write(ends[1], &bytes, bytes.count) == bytes.count)
        close(ends[1])
        var cleared = 0
        LidWatchdog.run(input: ends[0], pause: 0) { cleared += 1; return cleared == 3 }
        #expect(cleared == clears)
    }

    /// Nobody else is left to do it, so it never gives up.
    @Test func aDeadAppsSwitchIsTriedUntilTheKernelTakesIt() throws {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer { close(ends[0]) }
        close(ends[1])
        var tries = 0
        LidWatchdog.run(input: ends[0], pause: 0) { tries += 1; return tries == 1000 }
        #expect(tries == 1000)
    }

    /// The app itself as the watchdog: it must start, listen and leave without opening the app.
    @MainActor @Test func theAppRunsAsItsOwnWatchdog() async throws {
        let process = try #require(WatchdogProcess.start())
        #expect(process.beat())
        process.end(isClear: true)
        let deadline = ContinuousClock.now + .seconds(10)
        while process.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(process.exitStatus == 0)
        #expect(!process.beat())
    }

    /// One that dies at once, and one that never answers.
    @MainActor @Test(arguments: ["/usr/bin/true", "/usr/bin/yes"])
    func aProgramThatDoesNotAnswerIsNoWatchdog(_ path: String) {
        #expect(WatchdogProcess.start(path: path) == nil)
    }
}
