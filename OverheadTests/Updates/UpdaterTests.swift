import Foundation
import Testing
@testable import Overhead

/// (Also used by the render tests.) The updater with a fake release, clock, download and swap.
@MainActor
final class Bench {
    let store = SettingsStore(backend: InMemorySettingsBackend())
    let backend = InMemorySettingsBackend()
    var latest: Result<Data, any Error>
    var requests = 0
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var busy: String?
    var canInstall = true
    var prepareError: UpdateError?
    var swapError: UpdateError?
    var prepared: [String] = []
    var swapped: [String] = []
    var pages = 0
    var quits = 0
    var kept = 0
    var discarded = 0
    var duringLatest: (@MainActor () async -> Void)?
    var failedVersion: String?
    var ticks: [(delay: TimeInterval, work: @MainActor () -> Void)] = []

    init(_ version: String = "1.3.0", macOS: String = "26.0") {
        latest = .success(Self.json(version, macOS: macOS))
    }

    nonisolated static func json(_ version: String, macOS: String = "26.0", notes: String = "Faster") -> Data {
        Data(#"{"version":"\#(version)","minimumSystemVersion":"\#(macOS)","sha256":"\#(String(repeating: "a", count: 64))","size":10,"notes":"\#(notes)"}"#.utf8)
    }

    func updater(current: String = "1.2.0") -> Updater {
        Updater(
            current: AppVersion(current)!, system: AppVersion("26.4")!, settings: store, backend: backend,
            services: Updater.Services(
                latest: { [self] in requests += 1; await duringLatest?(); return try latest.get() },
                prepare: { [self] release, progress in
                    progress(0.5)
                    if let prepareError { throw prepareError }
                    prepared.append(release.version.text)
                    return PreparedUpdate(staging: URL(fileURLWithPath: "/nowhere"), version: release.version)
                },
                swap: { [self] update in
                    if let swapError { throw swapError }
                    swapped.append(update.version.text)
                },
                discard: { [self] _ in discarded += 1 },
                takeFailedVersion: { [self] in defer { failedVersion = nil }; return failedVersion },
                canInstall: { [self] in canInstall },
                busy: { [self] in busy },
                openReleasePage: { [self] in pages += 1 },
                quit: { [self] in quits += 1 },
                beforeRestart: { [self] in kept += 1 },
                now: { [self] in now },
                after: { [self] delay, work in ticks.append((delay, work)) }
            )
        )
    }

    func tick() {
        let due = ticks
        ticks = []
        for item in due { item.work() }
    }
}

struct AppVersionTests {
    @Test func versionsCompareByNumberNotByText() throws {
        let sorted = try ["1.2", "1.2.1", "1.9.0", "1.10.0", "2.0"].map { try #require(AppVersion($0)) }
        #expect(sorted == sorted.shuffled().sorted())
        #expect(AppVersion("1.2") == AppVersion("1.2.0"))
    }

    @Test(arguments: ["", "1", "1.2-beta", "v1.2", "1..2", "1.2.3.4", "1.-2", "1.2/../x", "1.99999999999999999999"])
    func anythingElseIsNoVersion(text: String) {
        #expect(AppVersion(text) == nil)
    }
}

struct UpdateReleaseTests {
    @Test func theDownloadIsTheNamedVersionsOwnFile() throws {
        let release = try UpdateRelease.decode(Bench.json("1.3.0"))
        #expect(release.download.absoluteString == "https://github.com/tlqqqqqi/overhead/releases/download/v1.3.0/Overhead.dmg")
        #expect(release.notes == "Faster")
    }

    @Test(arguments: [
        "not json", "{}",
        #"{"version":"1.3","minimumSystemVersion":"26.0","sha256":"abc","size":10,"notes":""}"#,
        #"{"version":"1.3","minimumSystemVersion":"26.0","sha256":"\#(String(repeating: "z", count: 64))","size":10,"notes":""}"#,
        #"{"version":"new","minimumSystemVersion":"26.0","sha256":"\#(String(repeating: "a", count: 64))","size":10,"notes":""}"#,
        #"{"version":"1.3","minimumSystemVersion":"26.0","sha256":"\#(String(repeating: "a", count: 64))","size":0,"notes":""}"#,
    ])
    func aMalformedFileIsRefused(text: String) {
        #expect(throws: (any Error).self) { try UpdateRelease.decode(Data(text.utf8)) }
    }
}

@MainActor
struct UpdaterTests {
    @Test func aNewerReleaseIsOfferedAndTheSameOrAnOlderOneIsNot() async {
        for (version, offered) in [("1.3.0", true), ("1.2.0", false), ("1.1.9", false)] {
            let bench = Bench(version)
            let updater = bench.updater()
            await updater.check()
            #expect((updater.phase == .available) == offered)
            #expect((updater.release != nil) == offered)
            if !offered { #expect(updater.phase == .upToDate) }
        }
    }

    @Test func aReleaseThisMacOSCannotRunIsNotOffered() async {
        let updater = Bench("1.3.0", macOS: "27.0").updater()
        await updater.check()
        #expect(updater.phase == .needsMacOS("27.0"))
        #expect(updater.release == nil)
    }

    /// What the restart carries over is kept as the app really quits for it, not before.
    @Test func onlyAQuitForTheUpdateKeepsWhatTheRestartCarries() async {
        let bench = Bench()
        let updater = bench.updater()
        updater.willQuit()
        await updater.check()
        await updater.install()
        #expect(updater.phase == .restarting)
        #expect(bench.kept == 0)
        updater.willQuit()
        #expect(bench.kept == 1)
        // Something kept the app from quitting; a later quit is an ordinary one.
        bench.tick()
        updater.willQuit()
        #expect(bench.kept == 1)
    }

    @Test func itChecksOnceADayByItself() async {
        let bench = Bench("1.2.0")
        let updater = bench.updater()
        await updater.checkIfDue()
        await updater.checkIfDue()
        #expect(bench.requests == 1)
        bench.now += 23 * 3600
        await updater.checkIfDue()
        #expect(bench.requests == 1)
        bench.now += 3600
        await updater.checkIfDue()
        #expect(bench.requests == 2)
        // A clock set back does not stop the checks.
        bench.now -= 40 * 24 * 3600
        await updater.checkIfDue()
        #expect(bench.requests == 3)
    }

    @Test func theSwitchTurnsOnlyTheDailyCheckOff() async {
        let bench = Bench()
        let updater = bench.updater()
        #expect(updater.checksDaily)
        updater.checksDaily = false
        await updater.checkIfDue()
        #expect(bench.requests == 0)
        await updater.check()
        #expect(updater.phase == .available)
    }

    /// Offline at the daily check: nothing is shown, and the next hour tries again.
    @Test func aFailedDailyCheckIsQuietAndRepeats() async {
        let bench = Bench()
        bench.latest = .failure(URLError(.notConnectedToInternet))
        let updater = bench.updater()
        await updater.checkIfDue()
        #expect(updater.phase == .idle)
        bench.latest = .success(Bench.json("1.3.0"))
        await updater.checkIfDue()
        #expect(updater.phase == .available)
    }

    @Test func aFailedCheckByHandSaysSo() async {
        let bench = Bench()
        bench.latest = .success(Data("<html>".utf8))
        let updater = bench.updater()
        await updater.check()
        #expect(updater.phase == .failed(UpdateError.check.message))
    }

    @Test func aFailedCheckKeepsAnUpdateAlreadyFound() async {
        let bench = Bench()
        let updater = bench.updater()
        await updater.check()
        bench.latest = .failure(URLError(.timedOut))
        await updater.check()
        #expect(updater.release?.version == AppVersion("1.3.0"))
        #expect(updater.phase == .available)
    }

    /// The button stays until the update is installed, also over a relaunch within the day.
    @Test func aFoundUpdateIsStillOfferedAfterARelaunch() async {
        let bench = Bench()
        await bench.updater().check()
        let relaunched = bench.updater()
        #expect(relaunched.phase == .available)
        let updated = bench.updater(current: "1.3.0")
        #expect(updated.phase == .idle)
        #expect(updated.release == nil)
    }

    @Test func oneClickDownloadsSwapsAndQuits() async {
        let bench = Bench()
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        #expect(bench.swapped == ["1.3.0"])
        #expect(bench.quits == 1)
        #expect(updater.phase == .restarting)
    }

    /// The download starts at once; only the restart waits for work in progress.
    @Test func workInProgressDelaysTheRestart() async {
        let bench = Bench()
        bench.busy = "Updates when the download finishes"
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        #expect(bench.prepared == ["1.3.0"])
        #expect(updater.phase == .waiting("Updates when the download finishes"))
        bench.tick()
        #expect(bench.quits == 0)
        bench.busy = nil
        bench.tick()
        #expect(bench.quits == 1)
        #expect(bench.swapped == ["1.3.0"])
    }

    @Test func aSecondClickOrCheckDoesNotStartASecondUpdate() async {
        let bench = Bench()
        bench.busy = "Busy"
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        await updater.install()
        await updater.check()
        #expect(bench.prepared == ["1.3.0"])
        #expect(updater.phase == .waiting("Busy"))
        #expect(bench.requests == 2)   // the check, and the look before the download
    }

    /// A release found days ago may be replaced or withdrawn by the time of the click.
    @Test func aClickInstallsTheNewestReleaseOrNoneWhenItWasWithdrawn() async {
        let bench = Bench()
        let updater = bench.updater()
        await updater.check()
        bench.latest = .success(Bench.json("1.4.0"))
        await updater.install()
        #expect(bench.swapped == ["1.4.0"])

        let other = Bench()
        let withdrawn = other.updater()
        await withdrawn.check()
        other.latest = .success(Bench.json("1.2.0"))
        await withdrawn.install()
        #expect(other.prepared.isEmpty)
        #expect(withdrawn.phase == .upToDate)
    }

    @Test func aClickDuringACheckInstallsWhenItEnds() async {
        let bench = Bench()
        let updater = bench.updater()
        await updater.check()
        bench.duringLatest = { [weak bench] in
            bench?.duringLatest = nil
            await updater.install()
        }
        await updater.check()
        #expect(bench.swapped == ["1.3.0"])
    }

    /// AppKit refuses to quit under a dialog: the button must come back.
    @Test func aRefusedQuitIsReported() async {
        let bench = Bench()
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        #expect(updater.phase == .restarting)
        bench.failedVersion = "1.3.0"
        bench.tick()
        #expect(updater.phase == .failed(UpdateError.didNotQuit.message))
        #expect(bench.failedVersion == nil)   // not told again at the next launch
    }

    @Test func quittingWhileWaitingRemovesTheStagedCopy() async {
        let bench = Bench()
        bench.busy = "Busy"
        let updater = bench.updater()
        updater.willQuit()
        #expect(bench.discarded == 0)
        await updater.check()
        await updater.install()
        updater.willQuit()
        #expect(bench.discarded == 1)
    }

    @Test func aFailedDownloadLeavesTheAppRunningAndCanBeRetried() async {
        let bench = Bench()
        bench.prepareError = .checksum
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        #expect(updater.phase == .failed(UpdateError.checksum.message))
        #expect(bench.quits == 0 && bench.swapped.isEmpty)
        bench.prepareError = nil
        await updater.install()
        #expect(bench.quits == 1)
    }

    @Test func aSwapThatCannotStartDoesNotQuit() async {
        let bench = Bench()
        bench.swapError = .place
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        #expect(updater.phase == .failed(UpdateError.place.message))
        #expect(bench.quits == 0)
    }

    @Test func aCopyThatCannotReplaceItselfOpensTheReleasePage() async {
        let bench = Bench()
        bench.canInstall = false
        let updater = bench.updater()
        await updater.check()
        await updater.install()
        #expect(bench.pages == 1)
        #expect(bench.prepared.isEmpty && bench.quits == 0)
        #expect(updater.phase == .available)
    }

    @Test func anUndoneSwapIsReportedOnTheNextLaunch() async {
        let bench = Bench()
        await bench.updater().check()
        bench.failedVersion = "1.3.0"
        let updater = bench.updater()
        #expect(updater.phase == .failed(UpdateError.didNotStart("1.3.0").message))
        #expect(updater.release != nil)
    }

    /// The panel's button shows only for an update on offer or under way.
    @Test func theButtonSaysWhatHappens() {
        #expect(UpdateButton.title(for: .upToDate, offered: false) == nil)
        #expect(UpdateButton.title(for: .failed("x"), offered: false) == nil)
        #expect(UpdateButton.title(for: .checking, offered: true) == "Update")
        #expect(UpdateButton.title(for: .downloading(0.424), offered: true) == "42%")
        #expect(UpdateButton.title(for: .failed("x"), offered: true) == "Update failed")
    }
}
