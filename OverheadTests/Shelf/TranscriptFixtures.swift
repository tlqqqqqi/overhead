import Foundation

/// Subtitle files as yt-dlp writes them, shortened: the shapes the transcript reads.
enum TranscriptFixtures {
    /// An uploaded track: one cue per caption, some over two lines, with styling tags and
    /// entities.
    static let uploadedVTT = """
    WEBVTT
    Kind: captions
    Language: en

    00:00:01.000 --> 00:00:03.500
    <i>Welcome</i> to the show.

    00:00:03.500 --> 00:00:06.000
    Today we talk about
    <b>rockets</b> &amp; engines.

    00:00:06.000 --> 00:00:08.000
    Today we talk about

    01:02:03.400 --> 01:02:05.000
    <v Narrator>The end.</v>
    """

    /// YouTube's automatic captions as VTT: every cue repeats the line before and adds the
    /// new words with inline word timings; short 10 ms cues only hold the previous line.
    static let automaticVTT = """
    WEBVTT
    Kind: captions
    Language: en

    00:00:00.160 --> 00:00:02.270 align:start position:0%
    \u{20}
    hello<00:00:00.480><c> everyone</c><00:00:00.800><c> and</c><00:00:01.120><c> welcome</c>

    00:00:02.270 --> 00:00:02.280 align:start position:0%
    hello everyone and welcome
    \u{20}

    00:00:02.280 --> 00:00:05.000 align:start position:0%
    hello everyone and welcome
    to<00:00:02.600><c.colorE5E5E5> the</c><00:00:02.900><c> show</c>

    00:00:05.000 --> 00:00:05.010 align:start position:0%
    to the show
    \u{20}

    00:00:05.010 --> 00:00:08.000 align:start position:0%
    to the show
    today<00:00:05.400><c> we</c><00:00:05.700><c> fly</c>
    """

    /// YouTube's json3 for automatic captions: a window event, word segments, and "\\n"
    /// append events between lines.
    static let automaticJSON3 = #"""
    {"wireMagic":"pb3","pens":[{}],"events":[
    {"tStartMs":0,"dDurationMs":8000,"id":1,"wpWinPosId":1,"wsWinStyleId":1},
    {"tStartMs":160,"dDurationMs":4840,"wWinId":1,"segs":[{"utf8":"hello","acAsrConf":0},{"utf8":" everyone","tOffsetMs":320,"acAsrConf":0}]},
    {"tStartMs":2270,"dDurationMs":2730,"wWinId":1,"aAppend":1,"segs":[{"utf8":"\n"}]},
    {"tStartMs":2280,"dDurationMs":2720,"wWinId":1,"segs":[{"utf8":"to"},{"utf8":" the","tOffsetMs":320},{"utf8":" show","tOffsetMs":620}]},
    {"tStartMs":3725000,"dDurationMs":1000,"wWinId":1,"segs":[{"utf8":"bye &amp; thanks"}]}
    ]}
    """#

    /// An uploaded track as SRT.
    static let uploadedSRT = """
    1
    00:00:01,000 --> 00:00:02,000
    {\\an8}First line

    2
    00:00:02,500 --> 00:00:04,000
    <font color="#fff">Second</font>
    line
    """

    static let emptyVTT = """
    WEBVTT
    Kind: captions
    Language: en

    """

    static let emptyJSON3 = #"{"wireMagic":"pb3","events":[{"tStartMs":0,"dDurationMs":1000,"id":1}]}"#

    /// The metadata run's line for a video with an automatic original-language track.
    static func infoLine(
        subtitles: String = "{}",
        automatic: String = #"{"en-orig":[{"ext":"json3","name":"English (Original)"}],"de":[{"ext":"json3","name":"German"}]}"#,
        language: String = #""en""#
    ) -> String {
        "OVH-TRANSCRIPT " + #"{"id":"abc123","title":"Rockets: a talk / part 1","channel":"Space Club","uploader":"spaceclub","webpage_url":"https://www.youtube.com/watch?v=abc123","thumbnail":"https://i.ytimg.com/vi/abc123/hq.jpg","language":"# + language + #","subtitles":"# + subtitles + #","automatic_captions":"# + automatic + "}"
    }
}
