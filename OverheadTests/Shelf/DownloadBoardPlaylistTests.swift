import Foundation
import Testing
@testable import Overhead

/// A playlist card turning into one card per video, run through the same queue.
struct DownloadBoardPlaylistTests {
    private let folder = URL(fileURLWithPath: "/tmp/Downloads/Talks [PLa]", isDirectory: true)

    private func playlist(_ id: String, _ count: Int, unavailable: Int = 0) -> PlaylistInfo {
        PlaylistInfo(
            id: id, title: "List \(id)", thumbnail: nil,
            entries: (1...count).map { PlaylistEntry(id: "\(id)-v\($0)", title: "Video \($0)") },
            unavailable: unavailable
        )
    }

    private func pageLink(_ id: String) -> URL { URL(string: "https://www.youtube.com/playlist?list=\(id)")! }

    /// A ready playlist card for `info`.
    private func ready(_ board: inout DownloadBoard, _ info: PlaylistInfo, options: DownloadOptions = DownloadOptions()) throws -> UUID {
        let made = board.choose(pageLink(info.id), options: options, now: 0)
        let id = try #require(made)
        board.setPlaylist(id, .ready(info))
        return id
    }

    /// The playlist card's download button; fails the test when it is refused.
    private func begin(_ board: inout DownloadBoard, _ id: UUID) throws -> [DownloadCard] {
        let started = board.beginPlaylist(id, folder: folder)
        return try #require(started)
    }

    private func videoIDs(_ cards: [DownloadCard]) -> [String] { cards.compactMap(\.videoID) }

    private func single(_ n: Int) -> URL { URL(string: "https://vimeo.com/\(n)")! }

    /// Ends running cards one at a time (the oldest running first) and collects what starts.
    private func drain(_ board: inout DownloadBoard) -> [String] {
        var order: [String] = []
        while let running = board.cards.last(where: \.isRunning) {
            board.apply(.finished(URL(fileURLWithPath: "/tmp/x.mp4")), to: running.id, now: 1)
            let started = board.promote()
            #expect(board.runningCards.count <= DownloadBoard.maxRunning)
            order += started.map { $0.videoID ?? $0.link.absoluteString }
        }
        return order
    }

    @Test func aPlaylistPageMakesALoadingWholePlaylistCard() throws {
        var board = DownloadBoard()
        let made = board.choose(pageLink("PLa"), options: DownloadOptions(), now: 0)
        let id = try #require(made)
        let card = try #require(board.cards.first)
        #expect(card.id == id)
        #expect(card.playlistState == .loading)
        #expect(card.wholePlaylist)
        #expect(card.qualityChoices == DownloadOptions.Quality.ceilings)
        // Not ready: the download button does nothing.
        #expect(board.beginPlaylist(id, folder: folder) == nil)
        #expect(board.begin(id) == nil)
        #expect(board.cards.first?.isChoosing == true)
    }

    @Test func aWatchLinkWithAListIsAVideoCardUntilTheSwitchIsOn() throws {
        var board = DownloadBoard()
        let link = URL(string: "https://www.youtube.com/watch?v=PLa-v2&list=PLa")!
        let made = board.choose(link, options: DownloadOptions(), now: 0)
        let id = try #require(made)
        #expect(board.cards.first?.playlistState == .loading)
        #expect(board.cards.first?.wholePlaylist == false)
        board.setWholePlaylist(id, true)
        #expect(board.cards.first?.wholePlaylist == false, "no switch before the playlist answers")
        board.setPlaylist(id, .ready(playlist("PLa", 3)))
        board.setWholePlaylist(id, true)
        #expect(board.cards.first?.wholePlaylist == true)
        #expect(board.cards.first?.qualityChoices == DownloadOptions.Quality.ceilings)
        board.setWholePlaylist(id, false)
        #expect(board.begin(id)?.isRunning == true)
    }

    @Test func aMixLinkIsAPlainVideoCard() throws {
        var board = DownloadBoard()
        board.choose(URL(string: "https://www.youtube.com/watch?v=abc&list=RDabc")!, options: DownloadOptions(), now: 0)
        #expect(board.cards.first?.playlistState == nil)
    }

    @Test func withThreeFreeSlotsTheFirstThreeRunInPlaylistOrderAtTheTop() throws {
        var board = DownloadBoard()
        board.start(single(1), now: 0)
        let failing = try #require(board.cards.first)
        board.apply(.failed(DownloadFailure("No")), to: failing.id, now: 0)
        let options = DownloadOptions(kind: .video, quality: .height(1440), subtitles: true)
        let id = try ready(&board, playlist("PLa", 5), options: options)
        let started = try begin(&board, id)
        #expect(videoIDs(started) == ["PLa-v1", "PLa-v2", "PLa-v3"])
        #expect(board.cards.contains { $0.id == id } == false)
        #expect(videoIDs(Array(board.cards.prefix(5))) == ["PLa-v1", "PLa-v2", "PLa-v3", "PLa-v4", "PLa-v5"])
        #expect(board.cards.prefix(5).map(\.isRunning) == [true, true, true, false, false])
        let first = try #require(board.cards.first)
        #expect(first.link == URL(string: "https://www.youtube.com/watch?v=PLa-v1"))
        #expect(first.title == "Video 1")
        #expect(first.group == "PLa")
        #expect(first.groupTitle == "List PLa")
        #expect(first.folder == folder)
        #expect(first.ceiling == .height(1440))
        #expect(first.capQuality)
        #expect(first.options == options)
        #expect(!first.wholePlaylist)
    }

    @Test func withOneFreeSlotOnlyTheFirstVideoRuns() throws {
        var board = DownloadBoard()
        board.start(single(1), now: 0)
        board.start(single(2), now: 0)
        let id = try ready(&board, playlist("PLa", 3))
        #expect(videoIDs(try begin(&board, id)) == ["PLa-v1"])
        #expect(drain(&board) == ["PLa-v2", "PLa-v3"])
    }

    /// Enqueue order, not display order: an older queued single first, then each playlist in
    /// the order it was started, each in playlist order.
    @Test func withNoFreeSlotTheQueueKeepsEnqueueOrderAcrossGroups() throws {
        var board = DownloadBoard()
        for n in 1...4 { board.start(single(n), now: 0) }
        let a = try ready(&board, playlist("PLa", 3))
        #expect(try begin(&board, a).isEmpty)
        let b = try ready(&board, playlist("PLb", 2))
        #expect(try begin(&board, b).isEmpty)
        #expect(drain(&board) == [
            "4", "PLa-v1", "PLa-v2", "PLa-v3", "PLb-v1", "PLb-v2",
        ])
    }

    @Test func videosAlreadyRunningOrQueuedAreNotAddedAgain() throws {
        var board = DownloadBoard()
        board.start(VideoLink.watchLink(videoID: "PLa-v2"), now: 0)
        let info = playlist("PLa", 3)
        let first = try ready(&board, info)
        #expect(board.alreadyOnBoard(info) == 1)
        _ = try begin(&board, first)
        #expect(board.cards.count(where: { $0.videoID == "PLa-v2" }) == 1)
        #expect(board.cards.count == 3)
        // The same playlist started again adds nothing.
        let again = try ready(&board, info)
        #expect(board.alreadyOnBoard(info) == 3)
        #expect(try begin(&board, again).isEmpty)
        #expect(board.cards.count == 3)
    }

    @Test func aCappedCardKeepsItsCeilingThroughTheProbeAndRetry() throws {
        var board = DownloadBoard()
        let id = try ready(&board, playlist("PLa", 3), options: DownloadOptions(quality: .height(1440)))
        let cards = try begin(&board, id)
        let tall = VideoFormats(heights: [2160, 1440, 1080].map { HeightChoice(height: $0, codec: .avc1) })
        let short = VideoFormats(heights: [1080, 720].map { HeightChoice(height: $0, codec: .avc1) })
        board.setProbe(cards[0].id, VideoProbe(formats: tall))
        board.setProbe(cards[1].id, VideoProbe(formats: short))
        board.setProbe(cards[2].id, VideoProbe())
        func card(_ index: Int) -> DownloadCard? { board.cards.first { $0.id == cards[index].id } }
        #expect(card(0)?.options.quality == .height(1440))
        #expect(card(1)?.options.quality == .height(1080))
        // No formats: the sort is capped at the ceiling, never Auto.
        #expect(card(2)?.options.quality == .height(1440))
        #expect(card(1)?.ceiling == .height(1440))
        board.apply(.failed(DownloadFailure("No")), to: cards[1].id, now: 1)
        let retry = board.retry(cards[1].id, now: 2)
        let retried = try #require(retry)
        #expect(retried.ceiling == .height(1440))
        board.setProbe(cards[1].id, VideoProbe(formats: tall))
        #expect(card(1)?.options.quality == .height(1440))
    }

    @Test func aCookieOrBotCheckFailurePausesTheRestOfItsPlaylist() throws {
        var board = DownloadBoard()
        let id = try ready(&board, playlist("PLa", 5))
        let cards = try begin(&board, id)
        board.start(single(9), now: 0)
        let blocked = DownloadFailure(reason: "Overhead needs Full Disk Access", detail: "x", fix: .fullDiskAccess)
        board.apply(.failed(blocked), to: cards[0].id, now: 1)
        // The single queued after the playlist still runs; the playlist's queued videos wait.
        #expect(board.promote().map(\.link) == [single(9)])
        #expect(board.queuedGroups == [DownloadBoard.QueuedGroup(id: "PLa", title: "List PLa", count: 2, paused: true)])
        board.apply(.finished(URL(fileURLWithPath: "/tmp/x.mp4")), to: cards[1].id, now: 2)
        #expect(board.promote().isEmpty)
        // Retrying one goes on with the rest.
        #expect(board.retry(cards[0].id, now: 3) != nil)
        board.apply(.finished(URL(fileURLWithPath: "/tmp/x.mp4")), to: cards[2].id, now: 4)
        #expect(videoIDs(board.promote()) == ["PLa-v4"])
    }

    private let blocked = DownloadFailure(reason: "Overhead needs Full Disk Access", detail: "x", fix: .fullDiskAccess)

    @Test func dismissingAPausedPlaylistsFailureAfterAVideoFinishedLetsTheRestGoOn() throws {
        var board = DownloadBoard()
        let cards = try begin(&board, try ready(&board, playlist("PLa", 5)))
        board.apply(.finished(URL(fileURLWithPath: "/tmp/x.mp4")), to: cards[1].id, now: 1)
        _ = board.promote()
        board.apply(.failed(blocked), to: cards[0].id, now: 2)
        #expect(board.promote().isEmpty)
        board.dismiss(cards[0].id)
        #expect(videoIDs(board.promote()) == ["PLa-v5"])
        #expect(board.queuedGroups.allSatisfy { !$0.paused })
    }

    @Test func dismissingAPausedPlaylistsFailureBeforeAnyVideoFinishedEndsThePlaylist() throws {
        var board = DownloadBoard()
        let cards = try begin(&board, try ready(&board, playlist("PLa", 5)))
        board.apply(.failed(blocked), to: cards[0].id, now: 1)
        board.dismiss(cards[0].id)
        #expect(board.queuedGroups.isEmpty)
        #expect(!board.cards.contains { $0.group == "PLa" && $0.isQueued })
        #expect(board.endedGroup("PLa") == nil) // two videos still run
        board.apply(.failed(DownloadFailure("No")), to: cards[1].id, now: 2)
        board.apply(.failed(DownloadFailure("No")), to: cards[2].id, now: 2)
        #expect(board.endedGroup("PLa")?.finished == 0)
    }

    @Test func aBotCheckIsSystemicAnUnavailableVideoIsNot() {
        let bot = YtDlpOutput.failure(from: [
            "ERROR: [youtube] abc: Sign in to confirm you\u{2019}re not a bot. This helps protect our community.",
        ], browser: "brave")
        #expect(bot.isSystemic)
        #expect(YtDlpOutput.failure(from: ["ERROR: Could not copy Chrome cookie database."], browser: "chrome").isSystemic)
        #expect(!YtDlpOutput.failure(from: ["ERROR: [youtube] abc: Video unavailable"], browser: nil).isSystemic)
    }

    @Test func anUnavailableVideoLetsThePlaylistGoOn() throws {
        var board = DownloadBoard()
        let id = try ready(&board, playlist("PLa", 4))
        let cards = try begin(&board, id)
        board.apply(.failed(DownloadFailure("Video unavailable")), to: cards[0].id, now: 1)
        #expect(videoIDs(board.promote()) == ["PLa-v4"])
    }

    @Test func queuedPlaylistVideosShowAsOneSummaryRow() throws {
        var board = DownloadBoard()
        let id = try ready(&board, playlist("PLa", 30))
        _ = try begin(&board, id)
        #expect(board.visibleCards.count == 3)
        #expect(board.queuedGroups == [DownloadBoard.QueuedGroup(id: "PLa", title: "List PLa", count: 27, paused: false)])
    }

    @Test func beginningALongPlaylistKeepsAnOlderFailure() throws {
        var board = DownloadBoard()
        board.start(single(1), now: 0)
        let failing = try #require(board.cards.first)
        board.apply(.failed(DownloadFailure("No")), to: failing.id, now: 0)
        let id = try ready(&board, playlist("PLa", 10))
        _ = try begin(&board, id)
        #expect(board.cards.contains { $0.link == single(1) && $0.failure != nil })
    }

    @Test func trimmingNeverDropsAFailureOfAPlaylistStillRunning() throws {
        var board = DownloadBoard()
        let id = try ready(&board, playlist("PLa", 4))
        let cards = try begin(&board, id)
        board.apply(.failed(DownloadFailure("Video unavailable")), to: cards[0].id, now: 1)
        _ = board.promote()
        board.apply(.finished(URL(fileURLWithPath: "/tmp/2.mp4")), to: cards[1].id, now: 2)
        board.apply(.finished(URL(fileURLWithPath: "/tmp/3.mp4")), to: cards[2].id, now: 3)
        for n in 1...4 { board.choose(single(n), options: DownloadOptions(), now: 4) }
        #expect(board.cards.contains { $0.id == cards[0].id })
        #expect(board.cards.count == DownloadBoard.maxCards)
    }

    @Test func thePlaylistsResultComesOnceWhenItsLastVideoEnds() throws {
        var board = DownloadBoard()
        let id = try ready(&board, playlist("PLa", 2))
        let cards = try begin(&board, id)
        board.apply(.finished(URL(fileURLWithPath: "/tmp/1.mp4")), to: cards[0].id, now: 1)
        #expect(board.endedGroup("PLa") == nil)
        board.apply(.failed(DownloadFailure("No")), to: cards[1].id, now: 2)
        #expect(board.endedGroup("PLa") == DownloadBoard.GroupResult(
            id: "PLa", title: "List PLa", folder: folder, finished: 1, failed: 1
        ))
        #expect(board.endedGroup("PLa") == nil)
    }
}
