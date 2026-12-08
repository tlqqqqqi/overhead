import Foundation
import Testing
@testable import Overhead

/// The adapter's `stream --micros` output, one JSON object per line.
struct AdapterStreamTests {
    private let fullLine = """
    {"type":"data","diff":false,"payload":{"title":"Song A","artist":"Band","album":"Record",\
    "bundleIdentifier":"com.example.player","playing":true,"playbackRate":1,\
    "durationMicros":180000000,"elapsedTimeMicros":30000000,"timestampEpochMicros":1700000000000000,\
    "shuffleMode":3}}
    """

    @Test func aFullLineGivesTheTrack() {
        var parser = AdapterStreamParser()
        guard case .nowPlaying(let track?) = parser.consume(fullLine) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.title == "Song A")
        #expect(track.artist == "Band")
        #expect(track.album == "Record")
        #expect(track.bundleIdentifier == "com.example.player")
        #expect(track.isPlaying)
        #expect(track.playbackRate == 1)
        #expect(track.duration == 180)
        #expect(track.elapsed == 30)
        #expect(track.timestamp == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(track.shuffle == .tracks)
    }

    /// YouTube's Previous and Next should be grey as soon as it plays. The
    /// payload lists the commands the player takes (MRCommand ids; disabled ones do not count).
    @Test func theSupportedCommandsAreRead() {
        var parser = AdapterStreamParser()
        let line = #"{"type":"data","diff":false,"payload":{"title":"V","bundleIdentifier":"b","playing":true,"supportedCommands":[{"id":0,"name":"Play","enabled":true},{"id":4,"name":"NextTrack","enabled":false},{"id":5,"enabled":true}]}}"#
        guard case .nowPlaying(let track?) = parser.consume(line) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.supportedCommands == [0, 5])
        guard case .nowPlaying(let plain?) = parser.consume(fullLine) else { return }
        #expect(plain.supportedCommands == nil)
    }

    @Test func aPartialLineMergesIntoTheLastOne() {
        var parser = AdapterStreamParser()
        _ = parser.consume(fullLine)
        let result = parser.consume(#"{"type":"data","diff":true,"payload":{"playing":false,"playbackRate":0}}"#)
        guard case .nowPlaying(let track?) = result else {
            Issue.record("expected a track")
            return
        }
        #expect(track.title == "Song A")
        #expect(track.artist == "Band")
        #expect(!track.isPlaying)
        #expect(track.playbackRate == 0)
    }

    @Test func aNullInAPartialLineRemovesTheKey() {
        var parser = AdapterStreamParser()
        _ = parser.consume(fullLine)
        let result = parser.consume(#"{"type":"data","diff":true,"payload":{"album":null,"title":"Song B"}}"#)
        guard case .nowPlaying(let track?) = result else {
            Issue.record("expected a track")
            return
        }
        #expect(track.title == "Song B")
        #expect(track.album == nil)
        #expect(track.artist == "Band")
    }

    @Test func aFullLineReplacesEverythingBefore() {
        var parser = AdapterStreamParser()
        _ = parser.consume(fullLine)
        let result = parser.consume(
            #"{"type":"data","diff":false,"payload":{"title":"Other","bundleIdentifier":"com.example.web","playing":true}}"#
        )
        guard case .nowPlaying(let track?) = result else {
            Issue.record("expected a track")
            return
        }
        #expect(track.title == "Other")
        #expect(track.artist == nil)
        #expect(track.album == nil)
        #expect(track.shuffle == .unknown)
    }

    @Test func artworkIsDecodedFromBase64() {
        var parser = AdapterStreamParser()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        let line = """
        {"type":"data","diff":false,"payload":{"title":"Song A","bundleIdentifier":"com.example.player",\
        "playing":true,"artworkData":"\(bytes.base64EncodedString())","artworkMimeType":"image/png"}}
        """
        guard case .nowPlaying(let track?) = parser.consume(line) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.artwork == bytes)
        #expect(track.artworkMimeType == "image/png")
    }

    @Test func badArtworkIsDroppedNotTheTrack() {
        var parser = AdapterStreamParser()
        let line = """
        {"type":"data","diff":false,"payload":{"title":"Song A","bundleIdentifier":"com.example.player",\
        "playing":true,"artworkData":"%%% not base64 %%%"}}
        """
        guard case .nowPlaying(let track?) = parser.consume(line) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.artwork == nil)
    }

    @Test func aMalformedLineIsSkippedAndKeepsTheState() {
        var parser = AdapterStreamParser()
        _ = parser.consume(fullLine)
        #expect(parser.consume("not json at all") == .skipped)
        #expect(parser.consume(#"{"type":"data","diff":true}"#) == .skipped)
        #expect(parser.consume(#"{"type":"other","diff":false,"payload":{}}"#) == .skipped)
        #expect(parser.consume("") == .skipped)
        let result = parser.consume(#"{"type":"data","diff":true,"payload":{"playing":false}}"#)
        guard case .nowPlaying(let track?) = result else {
            Issue.record("expected a track")
            return
        }
        #expect(track.title == "Song A")
    }

    @Test func anEmptyPayloadIsNothingPlaying() {
        var parser = AdapterStreamParser()
        _ = parser.consume(fullLine)
        #expect(parser.consume(#"{"type":"data","diff":false,"payload":{}}"#) == .nowPlaying(nil))
    }

    @Test func aPayloadWithoutTheMandatoryKeysIsNothingPlaying() {
        var parser = AdapterStreamParser()
        let line = #"{"type":"data","diff":false,"payload":{"artist":"Band","playing":true}}"#
        #expect(parser.consume(line) == .nowPlaying(nil))
    }

    @Test func aNegativeDurationIsDropped() {
        var parser = AdapterStreamParser()
        let line = """
        {"type":"data","diff":false,"payload":{"title":"Live","bundleIdentifier":"com.example.web",\
        "playing":true,"durationMicros":-1,"elapsedTimeMicros":-5}}
        """
        guard case .nowPlaying(let track?) = parser.consume(line) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.duration == nil)
        #expect(track.elapsed == nil)
    }

    @Test func resetForgetsTheMergedStateAndIgnoresDiffsUntilAFullPayload() {
        var parser = AdapterStreamParser()
        _ = parser.consume(fullLine)
        parser.reset()
        #expect(parser.consume(#"{"type":"data","diff":true,"payload":{"playing":false}}"#) == .skipped)
        #expect(parser.consume(#"{"type":"data","diff":false,"payload":{}}"#) == .nowPlaying(nil))
        #expect(parser.consume(#"{"type":"data","diff":true,"payload":{"title":"Song A"}}"#) == .nowPlaying(nil))
    }

    @Test func aDiffBeforeAnyFullPayloadIsIgnored() {
        var parser = AdapterStreamParser()
        #expect(parser.consume(#"{"type":"data","diff":true,"payload":{"playing":true}}"#) == .skipped)
    }

    @Test func aSnapshotIsABaselineForLaterDiffs() {
        var parser = AdapterStreamParser()
        _ = parser.consumeSnapshot(#"{"title":"Song A","bundleIdentifier":"com.example.player","playing":true}"#)
        guard case .nowPlaying(let track?) = parser.consume(#"{"type":"data","diff":true,"payload":{"playing":false}}"#) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.isPlaying == false)
    }

    @Test func artworkThatIsNotStrictBase64IsDropped() {
        var parser = AdapterStreamParser()
        let line = #"{"type":"data","diff":false,"payload":{"title":"A","bundleIdentifier":"b","playing":true,"artworkData":"%%not*base64%%"}}"#
        guard case .nowPlaying(let track?) = parser.consume(line) else {
            Issue.record("expected a track")
            return
        }
        #expect(track.artwork == nil)
    }
}

struct LineSplitterTests {
    @Test func linesSplitAcrossChunksAreJoined() {
        var splitter = LineSplitter()
        #expect(splitter.append(Data("{\"a\":".utf8)) == [])
        #expect(splitter.append(Data("1}\n{\"b\"".utf8)) == ["{\"a\":1}"])
        #expect(splitter.append(Data(":2}\n\n".utf8)) == ["{\"b\":2}"])
    }

    @Test func aMultiByteCharacterSplitAcrossChunksSurvives() {
        var splitter = LineSplitter()
        let bytes = Array("caf\u{e9}\n".utf8)
        #expect(splitter.append(Data(bytes[0..<4])) == [])
        #expect(splitter.append(Data(bytes[4...])) == ["caf\u{e9}"])
    }
}

struct AdapterCommandTests {
    @Test func eachCommandMapsToTheAdapterArguments() {
        #expect(NowPlayingCommand.play.adapterArguments == ["send", "0"])
        #expect(NowPlayingCommand.pause.adapterArguments == ["send", "1"])
        #expect(NowPlayingCommand.next.adapterArguments == ["send", "4"])
        #expect(NowPlayingCommand.previous.adapterArguments == ["send", "5"])
        #expect(NowPlayingCommand.setShuffle(true).adapterArguments == ["shuffle", "3"])
        #expect(NowPlayingCommand.setShuffle(false).adapterArguments == ["shuffle", "1"])
    }
}
