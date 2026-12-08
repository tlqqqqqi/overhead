import Foundation
import Testing
@testable import Overhead

struct TranscriptCueTests {
    private func lines(_ cues: [TranscriptCue]) -> [String] {
        cues.map { "[\(TranscriptMarkdown.timestamp($0.start))] \($0.text)" }
    }

    @Test func anUploadedTrackGivesOneLinePerCueWithoutTags() {
        let cues = TranscriptMarkdown.cues(vtt: TranscriptFixtures.uploadedVTT, automatic: false)
        #expect(lines(cues) == [
            "[00:00:01] Welcome to the show.",
            "[00:00:03] Today we talk about rockets & engines.",
            "[00:00:06] Today we talk about",
            "[01:02:03] The end.",
        ])
    }

    @Test func automaticCaptionsLoseTheirRollingDuplicatesAndWordTimings() {
        let cues = TranscriptMarkdown.cues(vtt: TranscriptFixtures.automaticVTT, automatic: true)
        #expect(lines(cues) == [
            "[00:00:00] hello everyone and welcome",
            "[00:00:02] to the show",
            "[00:00:05] today we fly",
        ])
    }

    /// A file whose one-space lines were trimmed to empty ones reads the same.
    @Test func emptyLinesInsideACueDoNotEndIt() {
        let trimmed = TranscriptFixtures.automaticVTT
            .components(separatedBy: "\n").map { $0 == " " ? "" : $0 }.joined(separator: "\n")
        #expect(trimmed != TranscriptFixtures.automaticVTT)
        #expect(TranscriptMarkdown.cues(vtt: trimmed, automatic: true)
            == TranscriptMarkdown.cues(vtt: TranscriptFixtures.automaticVTT, automatic: true))
    }

    @Test func json3GivesOneLinePerEventWithText() throws {
        let cues = try TranscriptMarkdown.cues(json3: Data(TranscriptFixtures.automaticJSON3.utf8), automatic: true)
        #expect(lines(cues) == [
            "[00:00:00] hello everyone",
            "[00:00:02] to the show",
            "[01:02:05] bye & thanks",
        ])
    }

    /// Review 1: a timestamp that is not a finite number in range skips its cue, never traps.
    @Test func malformedTimestampsSkipTheirCueAndKeepTheRest() throws {
        let vtt = """
        WEBVTT

        nan:00:01.000 --> 00:00:02.000
        Broken

        00:00:03.000 --> 00:00:04.000
        Fine
        """
        #expect(lines(TranscriptMarkdown.cues(vtt: vtt, automatic: false)) == ["[00:00:03] Fine"])
        let json = #"{"events":[{"tStartMs":1e300,"segs":[{"utf8":"huge"}]},{"tStartMs":-5000,"segs":[{"utf8":"negative"}]},{"tStartMs":2000,"segs":[{"utf8":"fine"}]}]}"#
        #expect(lines(try TranscriptMarkdown.cues(json3: Data(json.utf8), automatic: false)) == ["[00:00:02] fine"])
        #expect(TranscriptMarkdown.timestamp(.nan) == "00:00:00")
        #expect(TranscriptMarkdown.timestamp(.infinity) == "00:00:00")
    }

    /// Review 3: an uploaded track keeps a line said twice; automatic captions drop only a
    /// repeat in the same window that overlaps the line before.
    @Test func json3KeepsUploadedRepetitionsAndDropsOnlyOverlappingAutomaticRepeats() throws {
        let uploaded = #"{"events":[{"tStartMs":1000,"dDurationMs":500,"segs":[{"utf8":"Yes"}]},{"tStartMs":5000,"dDurationMs":500,"segs":[{"utf8":"Yes"}]}]}"#
        #expect(lines(try TranscriptMarkdown.cues(json3: Data(uploaded.utf8), automatic: false))
            == ["[00:00:01] Yes", "[00:00:05] Yes"])
        let automatic = #"{"events":[{"tStartMs":1000,"dDurationMs":3000,"wWinId":1,"segs":[{"utf8":"go"}]},{"tStartMs":2000,"dDurationMs":2000,"wWinId":1,"segs":[{"utf8":"go"}]},{"tStartMs":9000,"dDurationMs":1000,"wWinId":1,"segs":[{"utf8":"go"}]}]}"#
        #expect(lines(try TranscriptMarkdown.cues(json3: Data(automatic.utf8), automatic: true))
            == ["[00:00:01] go", "[00:00:09] go"])
    }

    /// Review 4: only the previous cue's tail carried into this cue's head is removed.
    @Test func aRollingCueKeepsANewLineThatRepeatsTheCarriedOne() {
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:02.000
        Go

        00:00:02.000 --> 00:00:03.000
        Go
        Go
        """
        #expect(lines(TranscriptMarkdown.cues(vtt: vtt, automatic: true)) == ["[00:00:01] Go", "[00:00:02] Go"])
    }

    /// Review 5: only subtitle tags are stripped; a literal comparison stays.
    @Test func onlyRecognisedSubtitleTagsAreStripped() throws {
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:02.000
        <ruby>x<rt>ex</rt></ruby> <lang en>is</lang> <u>a</u> &lt;b&gt; if x < y > z

        00:00:02.000 --> 00:00:03.000
        <font color="red">red</font>
        """
        #expect(lines(TranscriptMarkdown.cues(vtt: vtt, automatic: false))
            == ["[00:00:01] xex is a <b> if x < y > z", "[00:00:02] red"])
        let json = #"{"events":[{"tStartMs":0,"segs":[{"utf8":"when a < b and c > d"}]}]}"#
        #expect(lines(try TranscriptMarkdown.cues(json3: Data(json.utf8), automatic: true)) == ["[00:00:00] when a < b and c > d"])
    }

    /// Review 6: NOTE, STYLE and REGION blocks are not speech; one-space rows still are cue rows.
    @Test func vttCommentAndStyleBlocksAreSkipped() {
        let vtt = "WEBVTT\n\nSTYLE\n::cue { color: red }\n\nREGION\nid:fred\n\n"
            + "00:00:01.000 --> 00:00:02.000\n \nhello\n\nNOTE a comment\nspanning lines\n\n"
            + "00:00:02.000 --> 00:00:03.000\n\n\nNOTE\ntrailing comment\n"
        #expect(lines(TranscriptMarkdown.cues(vtt: vtt, automatic: true)) == ["[00:00:01] hello"])
    }

    /// Review 7: numeric references decode, in one pass (an escaped ampersand stays escaped).
    @Test func characterReferencesDecodeInOnePass() {
        #expect(TranscriptMarkdown.cleanCaption("it&#x27;s &#39;fine&#39;&#160;now &amp;lt; &#X41;") == "it's 'fine' now &lt; A")
        #expect(TranscriptMarkdown.cleanCaption("&#xZZ; &#1114112; &bogus;") == "&#xZZ; &#1114112; &bogus;")
    }

    @Test func srtIsReadLikeVTT() {
        let cues = TranscriptMarkdown.cues(vtt: TranscriptFixtures.uploadedSRT, automatic: false)
        #expect(lines(cues) == ["[00:00:01] First line", "[00:00:02] Second line"])
    }

    @Test func emptyFilesGiveNoCues() throws {
        #expect(TranscriptMarkdown.cues(vtt: TranscriptFixtures.emptyVTT, automatic: true).isEmpty)
        #expect(try TranscriptMarkdown.cues(json3: Data(TranscriptFixtures.emptyJSON3.utf8), automatic: true).isEmpty)
    }

    @Test func aFileIsReadByItsExtension() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = folder.appendingPathComponent("t.en-orig.json3")
        try Data(TranscriptFixtures.automaticJSON3.utf8).write(to: json)
        let vtt = folder.appendingPathComponent("t.en.vtt")
        try Data(TranscriptFixtures.automaticVTT.utf8).write(to: vtt)
        let ttml = folder.appendingPathComponent("t.en.ttml")
        try Data("<tt/>".utf8).write(to: ttml)
        #expect(try TranscriptMarkdown.cues(fileAt: json, automatic: true).count == 3)
        #expect(try TranscriptMarkdown.cues(fileAt: vtt, automatic: true).count == 3)
        #expect(throws: (any Error).self) { try TranscriptMarkdown.cues(fileAt: ttml, automatic: true) }
    }
}

struct TranscriptMarkdownTests {
    private let header = TranscriptHeader(
        title: "Rockets: a talk", channel: "Space Club",
        link: "https://www.youtube.com/watch?v=abc123", language: "en", automatic: true
    )

    @Test func theFileHasTheHeaderThenOneLinePerCue() {
        let text = TranscriptMarkdown.render(header: header, cues: [
            TranscriptCue(start: 0.16, text: "hello everyone"),
            TranscriptCue(start: 3725, text: "bye"),
        ])
        #expect(text == """
        # Rockets: a talk

        - Channel: Space Club
        - Link: https://www.youtube.com/watch?v=abc123
        - Language: en
        - Subtitles: auto-generated

        [00:00:00] hello everyone
        [01:02:05] bye

        """)
    }

    @Test func uploadedSubtitlesSaySoAndAMissingChannelIsLeftOut() {
        var uploaded = header
        uploaded.automatic = false
        uploaded.channel = nil
        let text = TranscriptMarkdown.render(header: uploaded, cues: [TranscriptCue(start: 1, text: "Hi")])
        #expect(text.contains("- Subtitles: uploaded\n"))
        #expect(!text.contains("Channel"))
    }

    @Test func theFileNameIsTheTitleMadeSafe() {
        #expect(TranscriptMarkdown.fileName(title: "Rockets: a talk / part 1") == "Rockets - a talk - part 1.md")
        #expect(TranscriptMarkdown.fileName(title: "  ") == "Transcript.md")
        #expect(TranscriptMarkdown.fileName(title: ".hidden") == "hidden.md")
        let long = TranscriptMarkdown.fileName(title: String(repeating: "\u{00E9}", count: 300))
        #expect(long.utf8.count <= 200)
        #expect(long.hasSuffix(".md"))
    }
}

struct TranscriptSourceTests {
    @Test func theMetadataLineGivesTheHeaderAndTheOriginalTrack() throws {
        let source = try #require(TranscriptSource.parse(TranscriptFixtures.infoLine()))
        #expect(source.id == "abc123")
        #expect(source.track == SubtitleTrack(code: "en-orig", automatic: true))
        #expect(source.header == TranscriptHeader(
            title: "Rockets: a talk / part 1", channel: "Space Club",
            link: "https://www.youtube.com/watch?v=abc123", language: "en", automatic: true
        ))
        #expect(source.thumbnail == URL(string: "https://i.ytimg.com/vi/abc123/hq.jpg"))
    }

    @Test func uploadedSubtitlesWinOverAutomaticOnes() throws {
        let line = TranscriptFixtures.infoLine(subtitles: #"{"en":[{"ext":"vtt"}]}"#)
        let source = try #require(TranscriptSource.parse(line))
        #expect(source.track == SubtitleTrack(code: "en", automatic: false))
        #expect(source.header.automatic == false)
        #expect(source.header.language == "en")
    }

    @Test func noTrackInTheOriginalLanguageMeansNoSubtitles() throws {
        let source = try #require(TranscriptSource.parse(TranscriptFixtures.infoLine(automatic: "{}")))
        #expect(source.track == nil)
    }

    /// Review 5: a title is never treated as subtitle markup.
    @Test func aTitleWithAngleBracketsSurvives() throws {
        let line = TranscriptFixtures.infoLine().replacingOccurrences(of: "Rockets: a talk / part 1", with: "Why x < y > z")
        let source = try #require(TranscriptSource.parse(line))
        #expect(source.header.title == "Why x < y > z")
        #expect(TranscriptMarkdown.fileName(title: source.header.title) == "Why x < y > z.md")
        #expect(TranscriptMarkdown.render(header: source.header, cues: []).hasPrefix("# Why x < y > z\n"))
    }

    @Test func otherLinesAreNotTheMetadata() {
        #expect(TranscriptSource.parse("[youtube] Extracting URL") == nil)
    }
}
