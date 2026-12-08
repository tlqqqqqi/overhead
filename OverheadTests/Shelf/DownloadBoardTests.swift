import Foundation
import Testing
@testable import Overhead

struct DownloadBoardTests {
    private let link = URL(string: "https://www.youtube.com/watch?v=Xy12AbCd-34")!
    private let other = URL(string: "https://vimeo.com/123")!

    @Test func aStartedDownloadIsARunningCardNamedByItsIDUntilTheTitleArrives() throws {
        var board = DownloadBoard()
        let id = board.start(link, now: 10)
        let card = try #require(board.cards.first)
        #expect(card.id == id)
        #expect(card.phase == .running(nil, size: nil))
        #expect(card.site == "YouTube")
        #expect(card.displayTitle == "Xy12AbCd-34")
        #expect(board.running?.id == id)
    }

    @Test func threeDownloadsRunAtOnceAndAFourthWaitsQueued() {
        var board = DownloadBoard()
        let ids = (0..<4).map { board.start(URL(string: "https://vimeo.com/\($0)")!, now: Double($0)) }
        #expect(board.runningCards.count == DownloadBoard.maxRunning)
        #expect(board.cards.first { $0.id == ids[3] }?.phase == .queued)
        #expect(board.promote().isEmpty)
    }

    @Test func whenOneEndsTheOldestQueuedCardStarts() {
        var board = DownloadBoard()
        let ids = (0..<5).map { board.start(URL(string: "https://vimeo.com/\($0)")!, now: Double($0)) }
        board.apply(.finished(URL(fileURLWithPath: "/tmp/0.mp4")), to: ids[0], now: 9)
        #expect(board.promote().map(\.id) == [ids[3]])
        #expect(board.cards.first { $0.id == ids[3] }?.isRunning == true)
        #expect(board.cards.first { $0.id == ids[4] }?.phase == .queued)
    }

    @Test func eachEventReachesOnlyItsOwnCard() {
        var board = DownloadBoard()
        let first = board.start(link, now: 0)
        let second = board.start(other, now: 1)
        board.apply(.progress(0.3, size: 10), to: first, now: 2)
        board.apply(.failed(DownloadFailure("No")), to: second, now: 2)
        #expect(board.cards.first { $0.id == first }?.phase == .running(0.3, size: 10))
        #expect(board.cards.first { $0.id == second }?.failure?.reason == "No")
    }

    @Test func aQueuedCardIsDismissedAndAChoosingCardBeginsQueuedWhenFull() throws {
        var board = DownloadBoard()
        let ids = (0..<4).map { board.start(URL(string: "https://vimeo.com/\($0)")!, now: Double($0)) }
        board.dismiss(ids[3])
        #expect(board.cards.count == 3)
        let made = board.choose(link, options: DownloadOptions(), now: 5)
        let choosing = try #require(made)
        #expect(board.begin(choosing)?.phase == .queued)
    }

    @Test func pastingALinkThatAlreadyRunsOrWaitsReturnsThatCardInsteadOfASecondRun() throws {
        var board = DownloadBoard()
        let made = board.choose(link, options: DownloadOptions(), now: 0)
        let running = try #require(made)
        board.begin(running)
        #expect(board.choose(link, options: DownloadOptions(), now: 1) == running)
        let sameVideo = URL(string: "https://youtu.be/Xy12AbCd-34")!
        #expect(board.choose(sameVideo, options: DownloadOptions(), now: 2) == running)
        for index in 0..<3 { board.start(URL(string: "https://vimeo.com/\(index)")!, now: 3) }
        let madeQueued = board.choose(other, options: DownloadOptions(), now: 4)
        let queued = try #require(madeQueued)
        #expect(board.begin(queued)?.phase == .queued)
        #expect(board.choose(other, options: DownloadOptions(), now: 5) == queued)
        #expect(board.cards.count(where: { $0.link == link || $0.link == other }) == 2)
    }

    @Test func trimmingNeverDropsRunningQueuedOrChoosingCards() {
        var board = DownloadBoard()
        for index in 0..<5 { board.start(URL(string: "https://vimeo.com/\(index)")!, now: 0) }
        for index in 0..<3 { board.choose(URL(string: "https://vimeo.com/c\(index)")!, options: DownloadOptions(), now: 0) }
        #expect(board.cards.count == 8)
    }

    @Test func infoGivesTheTitleAndThumbnail() throws {
        var board = DownloadBoard()
        board.start(link, now: 0)
        let thumb = URL(string: "https://i.ytimg.com/vi/Xy12AbCd-34/hq.jpg")!
        board.apply(.info(VideoInfo(id: "Xy12AbCd-34", title: "A talk", thumbnail: thumb)), now: 1)
        let card = try #require(board.cards.first)
        #expect(card.displayTitle == "A talk")
        #expect(card.thumbnail == thumb)
    }

    @Test func progressUpdatesTheRunningCard() {
        var board = DownloadBoard()
        board.start(link, now: 0)
        board.apply(.progress(0.42, size: 56_000_000), now: 1)
        #expect(board.cards.first?.phase == .running(0.42, size: 56_000_000))
    }

    @Test func aFailureStaysAsACardWithItsReasonAndEndsTheRun() throws {
        var board = DownloadBoard()
        board.start(link, now: 0)
        let failure = DownloadFailure(reason: "Video unavailable", detail: "ERROR: Video unavailable")
        let outcome = board.apply(.failed(failure), now: 5)
        #expect(board.cards.first?.phase == .failed(failure))
        #expect(board.running == nil)
        #expect(outcome == .ended(.failed))
    }

    @Test func retryRunsTheSameCardAgain() throws {
        var board = DownloadBoard()
        let id = board.start(link, now: 0)
        board.apply(.failed(DownloadFailure("No")), now: 1)
        #expect(board.retry(id, now: 2)?.link == link)
        #expect(board.cards.count == 1)
        #expect(board.cards.first?.phase == .running(nil, size: nil))
        #expect(board.running?.id == id)
    }

    @Test func retryIsRefusedForACardThatDidNotFail() throws {
        var board = DownloadBoard()
        let running = board.start(other, now: 2)
        #expect(board.retry(running, now: 3) == nil)
    }

    @Test func aFinishedDownloadIsACardWithItsFile() {
        var board = DownloadBoard()
        board.start(link, now: 0)
        let file = URL(fileURLWithPath: "/tmp/Downloads/A talk [Xy12AbCd-34].mp4")
        let outcome = board.apply(.finished(file), now: 30)
        #expect(board.cards.first?.phase == .finished(file))
        #expect(outcome == .ended(.finished))
        #expect(board.running == nil)
    }

    @Test func aCancelledDownloadLeavesNoCard() {
        var board = DownloadBoard()
        board.start(link, now: 0)
        let outcome = board.apply(.cancelled, now: 3)
        #expect(board.cards.isEmpty)
        #expect(outcome == .ended(.cancelled))
    }

    @Test func eventsWithNothingRunningAreIgnored() {
        var board = DownloadBoard()
        #expect(board.apply(.progress(0.5), now: 0) == nil)
        #expect(board.cards.isEmpty)
    }

    @Test func dismissRemovesAFailedOrFinishedCardButNotARunningOne() throws {
        var board = DownloadBoard()
        let first = board.start(link, now: 0)
        board.dismiss(first)
        #expect(board.cards.count == 1)
        board.apply(.failed(DownloadFailure("No")), now: 1)
        board.dismiss(first)
        #expect(board.cards.isEmpty)
    }

    @Test func aFinishedCardLeavesTwoMinutesAfterItFinishedFailuresStay() throws {
        var board = DownloadBoard()
        board.start(link, now: 0)
        board.apply(.failed(DownloadFailure("No")), now: 1)
        board.start(other, now: 2)
        board.apply(.finished(URL(fileURLWithPath: "/tmp/x.mp4")), now: 10)
        board.expire(now: 10 + DownloadBoard.finishedStays - 1)
        #expect(board.cards.count == 2)
        board.expire(now: 10 + DownloadBoard.finishedStays)
        #expect(board.cards.count == 1)
        #expect(board.cards.first?.link == link)
    }

    @Test func atMostSixCardsTheOldestEndedOneGoes() throws {
        var board = DownloadBoard()
        for index in 0..<7 {
            board.start(URL(string: "https://vimeo.com/\(index)")!, now: Double(index))
            board.apply(.failed(DownloadFailure("No")), now: Double(index))
        }
        #expect(board.cards.count == DownloadBoard.maxCards)
        #expect(board.cards.map(\.link.lastPathComponent) == ["6", "5", "4", "3", "2", "1"])
    }
}

extension DownloadBoard {
    /// The newest running card's event.
    @discardableResult
    mutating func apply(_ event: DownloadEvent, now: TimeInterval) -> Outcome? {
        guard let id = running?.id else { return nil }
        return apply(event, to: id, now: now)
    }
}

struct DownloadFailureTests {
    private let fullDiskAccessLines = [
        "[youtube] Extracting URL: https://www.youtube.com/watch?v=Xy12AbCd-34",
        "ERROR: could not find brave cookies database in \"/Users/someone/Library/Application Support/BraveSoftware/Brave-Browser\"",
    ]

    @Test func aMissingCookieDatabaseMeansFullDiskAccess() {
        let failure = YtDlpOutput.failure(from: fullDiskAccessLines, browser: "brave")
        #expect(failure.reason == "Overhead needs Full Disk Access to read Brave cookies")
        #expect(failure.fix == .fullDiskAccess)
        #expect(failure.detail == fullDiskAccessLines.joined(separator: "\n"))
    }

    @Test func operationNotPermittedOnTheCookieFileMeansFullDiskAccess() {
        let failure = YtDlpOutput.failure(from: [
            "ERROR: [Errno 1] Operation not permitted: '/Users/someone/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies'",
        ], browser: "safari")
        #expect(failure.reason == "Overhead needs Full Disk Access to read Safari cookies")
        #expect(failure.fix == .fullDiskAccess)
    }

    @Test func aLockedDatabaseKeepsTheOldAdvice() {
        let failure = YtDlpOutput.failure(from: [
            "ERROR: Could not copy Chrome cookie database. See https://github.com/yt-dlp/yt-dlp/issues/7271 for more info",
        ], browser: "chrome")
        #expect(failure.reason == YtDlpOutput.cookieFailure)
        #expect(failure.fix == nil)
    }

    @Test func otherErrorsKeepTheirShortReasonAndTheFullText() {
        let lines = ["WARNING: [youtube] No title found", "ERROR: [youtube] Xy12AbCd-34: Video unavailable. Sorry."]
        let failure = YtDlpOutput.failure(from: lines, browser: "brave")
        #expect(failure.reason == "Video unavailable")
        #expect(failure.detail == lines.joined(separator: "\n"))
        #expect(failure.fix == nil)
    }

    @Test func theBrowserNameReadsLikeTheApp() {
        #expect(CookieBrowser.displayName(of: "brave") == "Brave")
        #expect(CookieBrowser.displayName(of: "chrome") == "Chrome")
        #expect(CookieBrowser.displayName(of: "safari") == "Safari")
        #expect(CookieBrowser.displayName(of: "firefox") == "Firefox")
        #expect(CookieBrowser.displayName(of: "edge") == "Edge")
        #expect(CookieBrowser.displayName(of: nil) == "the browser's")
    }

    @Test func theSettingsLinkOpensFullDiskAccess() {
        #expect(DownloadFailure.Fix.fullDiskAccess.settingsURL.absoluteString
            == "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
    }
}

struct VideoInfoLineTests {
    @Test func theInfoLineGivesIDThumbnailPartsSizeAndTitle() {
        let line = "OVH-INFO Xy12AbCd-34\thttps://i.ytimg.com/vi/Xy12AbCd-34/hq.jpg\t137+140\t52428800.5\tA talk\twith a tab"
        #expect(YtDlpOutput.parse(line) == .info(VideoInfo(
            id: "Xy12AbCd-34", title: "A talk\twith a tab",
            thumbnail: URL(string: "https://i.ytimg.com/vi/Xy12AbCd-34/hq.jpg"),
            parts: 2, size: 52_428_800
        )))
    }

    @Test func missingFieldsAreNil() {
        #expect(YtDlpOutput.parse("OVH-INFO abc\tNA\tNA\tNA\tNA") == .info(VideoInfo(id: "abc", title: nil, thumbnail: nil)))
    }

    @Test func onlyAWebThumbnailIsKept() {
        #expect(YtDlpOutput.parse("OVH-INFO abc\tfile:///etc/x.jpg\t18\tNA\tT") == .info(VideoInfo(id: "abc", title: "T", thumbnail: nil)))
    }
}
