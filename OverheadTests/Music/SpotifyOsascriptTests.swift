import Foundation
import Testing
@testable import Overhead

/// A crash: spotify's scripts ran in NSAppleScript on a background queue too.
struct SpotifyOsascriptTests {
    let sep = "\u{1F}"

    @Test func parsesShuffle() {
        #expect(AppleScriptSpotify.parseShuffle("true\(sep)false\n") == SpotifyShuffleState(isOn: true, isAllowed: false))
        #expect(AppleScriptSpotify.parseShuffle("false\(sep)true") == SpotifyShuffleState(isOn: false, isAllowed: true))
    }

    @Test func malformedOrEmptyShuffleIsNil() {
        #expect(AppleScriptSpotify.parseShuffle("") == nil)
        #expect(AppleScriptSpotify.parseShuffle("true") == nil)
        #expect(AppleScriptSpotify.parseShuffle("yes\(sep)true") == nil)
        #expect(AppleScriptSpotify.parseShuffle("true,true") == nil)
    }

    @Test func parsesCoverWithCommasAndQuotes() {
        let cover = AppleScriptSpotify.parseCover("Song, \"Live\", 1,5\(sep)https://i.scdn.co/image/ab\n")
        #expect(cover?.name == "Song, \"Live\", 1,5")
        #expect(cover?.url == URL(string: "https://i.scdn.co/image/ab"))
    }

    @Test func malformedOrEmptyCoverIsNil() {
        #expect(AppleScriptSpotify.parseCover("") == nil)
        #expect(AppleScriptSpotify.parseCover("Song") == nil)
        #expect(AppleScriptSpotify.parseCover("Song\(sep)http://x/y") == nil)
        #expect(AppleScriptSpotify.parseCover("Song\(sep)") == nil)
    }

    @Test func confirmationIsTrueOnly() {
        #expect(AppleScriptSpotify.parseConfirmation("true\n") == true)
        #expect(AppleScriptSpotify.parseConfirmation("") == nil)
        #expect(AppleScriptSpotify.parseConfirmation("false") == nil)
    }

    @MainActor @Test func realReadsDoNotCrash() async {
        let spotify = AppleScriptSpotify()
        let shuffle: SpotifyShuffleState?? = await withCheckedContinuation { c in
            spotify.readShuffle { c.resume(returning: $0) }
        }
        let cover: Bool = await withCheckedContinuation { c in
            spotify.readCover { _ in c.resume(returning: true) }
        }
        #expect(shuffle != nil && cover)
    }
}
