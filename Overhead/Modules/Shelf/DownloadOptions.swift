import Foundation

/// What to download from a video link, chosen on its card before it starts.
struct DownloadOptions: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// `transcript`: the subtitles alone, saved as a Markdown file (`YtDlpTranscriber`).
        case video, audio, transcript

        var title: String { rawValue.capitalized }
    }

    /// YouTube's quality menu: Auto, then one of the video's own heights.
    enum Quality: Hashable, Sendable, Codable {
        /// The highest height the video has, always as an MP4 QuickTime plays
        /// (`VideoFormats.autoQuality`).
        case auto
        case height(Int)
        /// A ready-made progressive MP4 whose codec and size the site leaves unknown
        /// (Instagram's formats 1-3).
        case readyMP4

        var title: String {
            switch self {
            case .auto: "Auto"
            case let .height(height): "\(height)p"
            case .readyMP4: "MP4"
            }
        }

        /// YouTube's small mark beside the height.
        var badge: String? {
            guard case let .height(height) = self else { return nil }
            if height >= 4320 { return "8K" }
            if height >= 2160 { return "4K" }
            if height >= 1080 { return "HD" }
            return nil
        }

        /// A playlist card's picker: each video's own heights are not known yet, so the
        /// quality is a ceiling.
        static let ceilings: [Quality] = [.auto, .height(2160), .height(1440), .height(1080), .height(720)]

        /// This quality as a ceiling over one video's heights: the highest at or below it, the
        /// lowest when every height is above it; Auto for an Auto ceiling or no heights.
        func capped(to heights: [HeightChoice]) -> Quality {
            guard case let .height(ceiling) = self, let lowest = heights.map(\.height).min() else { return .auto }
            return .height(heights.map(\.height).filter { $0 <= ceiling }.max() ?? lowest)
        }

        /// Stored as "auto" or "1080p"; the earlier "best", "p1080" and "p720" still read.
        init(from decoder: Decoder) throws {
            let text = try decoder.singleValueContainer().decode(String.self)
            switch text.lowercased() {
            case "auto", "best": self = .auto
            case "mp4": self = .readyMP4
            default:
                let digits = text.filter(\.isNumber)
                guard let height = Int(digits), height > 0 else { self = .auto; return }
                self = .height(height)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(self == .auto || self == .readyMP4 ? title.lowercased() : title)
        }
    }

    enum AudioFormat: String, Codable, CaseIterable, Sendable {
        case m4a, mp3

        var title: String { rawValue.uppercased() }
    }

    var kind: Kind = .video
    var quality: Quality = .auto
    /// Embedded as a soft track, in the video's original language. Video only.
    var subtitles = false
    var audioFormat: AudioFormat = .m4a

    /// A remembered height the next video does not offer becomes Auto.
    mutating func fit(to choices: [Quality]) {
        if !choices.contains(quality) { quality = .auto }
    }

    /// yt-dlp's format options: everything between the fixed options and the output folder.
    /// Subtitles need the one track found before the download; without it none are asked. A
    /// height is taken exactly, in the container its codec allows; without the video's formats
    /// it only caps the sort. Auto is the video's highest height (`VideoFormats.autoQuality`);
    /// without its formats, the best AV1 or H.264. A video's codec is printed, so a VP9 one is
    /// converted to MP4 after the download (`MP4Conversion`).
    func ytDlpArguments(subtitleTrack: SubtitleTrack? = nil, formats: VideoFormats? = nil) -> [String] {
        switch kind {
        case .video:
            var subs: [String] = []
            if subtitles, let track = subtitleTrack {
                // An uploaded track: `--embed-subs` alone fetches it and deletes the file after
                // embedding; with `--write-subs` yt-dlp would keep the file beside the video.
                subs = (track.automatic ? ["--write-auto-subs"] : []) + ["--sub-langs", track.code, "--embed-subs"]
            }
            subs += ["--print", "before_dl:\(MP4Conversion.codecTag)%(vcodec)s"]
            let mp4 = ["--merge-output-format", "mp4", "--remux-video", "mp4"]
            let quality = self.quality == .auto ? formats?.autoQuality ?? .auto : self.quality
            if quality == .readyMP4, let ids = formats?.readyMP4IDs, !ids.isEmpty {
                // Exactly the probed files, the last listed (yt-dlp lists the best last) first.
                return ["-f", ids.reversed().joined(separator: "/")] + mp4 + subs
            }
            if case let .height(height) = quality, let choice = formats?.heights.first(where: { $0.height == height }) {
                let fallback = "b[height=\(height)]/bv*+ba/b"
                switch choice.codec {
                case .avc1, .av01:
                    let codec = choice.codec.rawValue
                    return ["-f", "bv*[height=\(height)][vcodec^=\(codec)]+ba/\(fallback)", "-S", "acodec:aac"] + mp4 + subs
                case .unnamedMP4:
                    return ["-f", "b[height=\(height)][ext=mp4]/bv*[height=\(height)]+ba/\(fallback)"] + mp4 + subs
                case .hevc, .vp9, .other:
                    // Made an MP4 after the download: HEVC remuxed, the rest converted to H.264.
                    return ["-f", "bv*[height=\(height)]+ba/\(fallback)", "-S", "acodec:aac", "--merge-output-format", "mkv"] + subs
                }
            }
            if case let .height(height) = quality {
                // What `-t mp4` expands to, with the resolution capped.
                return mp4 + ["-S", "vcodec:h264,lang,quality,res:\(height),fps,hdr:12,acodec:aac"] + subs
            }
            // Without the video's formats: the highest AV1 or H.264, then a ready-made MP4, VP9
            // (converted) last.
            let playable = "[vcodec~='^(av01|avc1)']"
            return ["-f", "bv*\(playable)+ba/b\(playable)/b[ext=mp4][vcodec^=?avc1]/bv*+ba/b"] + mp4
                + ["-S", "lang,quality,res,fps,hdr:12,vcodec,acodec:aac"] + subs
        case .audio:
            switch audioFormat {
            case .m4a: return ["-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a"]
            // What `-t mp3` expands to.
            case .mp3: return ["-f", "ba[acodec^=mp3]/ba/b", "-x", "--audio-format", "mp3"]
            }
        case .transcript:
            // Its own runs (`YtDlpCommand.transcriptArguments`): no format is ever asked.
            return []
        }
    }
}

/// The video codec a height comes in, as far as the container goes.
enum VideoCodec: String, Equatable, Sendable {
    /// H.264 and AV1 go in an MP4 that QuickTime plays (AV1 is decoded in hardware on M3 and later).
    case avc1, av01
    /// A ready-made progressive MP4 whose codec the site does not name (H.264 in practice).
    case unnamedMP4 = "mp4"
    /// HEVC: downloaded into MKV, then remuxed to an MP4 QuickTime plays (tagged hvc1).
    case hevc
    /// VP9 (and VP8): downloaded into MKV, then converted to an H.264 MP4.
    case vp9
    /// Any other named codec: downloaded into MKV, then converted to an H.264 MP4.
    case other

    /// Best first at one height: AV1, H.264, a ready-made MP4, then those made an MP4 after
    /// the download, the cheapest first.
    static let preference: [VideoCodec] = [.av01, .avc1, .unnamedMP4, .hevc, .vp9, .other]

    /// Downloaded as it comes, already an MP4 QuickTime plays.
    var isMP4: Bool { self == .av01 || self == .avc1 || self == .unnamedMP4 }

    /// yt-dlp's codec name, e.g. "vp09.00.40.08", "hvc1.1.6.L120.90", "avc1.640028".
    init(ytDlp name: String) {
        let name = name.lowercased()
        self = if name.hasPrefix("avc1") || name.hasPrefix("h264") { .avc1 }
            else if name.hasPrefix("av01") { .av01 }
            else if ["hvc1", "hev1", "hevc", "h265"].contains(where: name.hasPrefix) { .hevc }
            else if ["vp9", "vp09", "vp8", "vp08"].contains(where: name.hasPrefix) { .vp9 }
            else { .other }
    }
}

/// One height of the video, in its best codec (`VideoCodec.preference`).
struct HeightChoice: Equatable, Sendable {
    var height: Int
    var codec: VideoCodec

    /// Downloaded as MKV and made an MP4 afterwards.
    var isMKV: Bool { !codec.isMP4 }
}

/// The heights the video really has, from the metadata run's `formats`, highest first.
struct VideoFormats: Equatable, Sendable {
    var heights: [HeightChoice]
    /// The ready-made progressive MP4s of unknown size, by format id, as listed: the "MP4"
    /// entry downloads exactly one of them.
    var readyMP4IDs: [String] = []

    var hasReadyMP4: Bool { !readyMP4IDs.isEmpty }

    /// Without the video's formats (the run failed or timed out).
    static let fallbackChoices: [DownloadOptions.Quality] = [.auto, .height(1080), .height(720)]

    /// The picker's entries: Auto, then every height, then the ready-made MP4.
    var choices: [DownloadOptions.Quality] {
        [.auto] + heights.map { .height($0.height) } + (hasReadyMP4 ? [.readyMP4] : [])
    }

    /// What Auto takes: the highest height. When only VP9 has it and a ready-made MP4 of
    /// unknown size exists (Instagram), that MP4 instead of a conversion.
    var autoQuality: DownloadOptions.Quality {
        guard let top = heights.first else { return hasReadyMP4 ? .readyMP4 : .auto }
        return !top.codec.isMP4 && hasReadyMP4 ? .readyMP4 : .height(top.height)
    }

    /// Reads the metadata line; nil without any video format.
    static func parse(fromProbe line: String) -> VideoFormats? {
        guard line.hasPrefix(SubtitleTrack.probeTag),
              let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(SubtitleTrack.probeTag.count).utf8)),
              let formats = (object as? [String: Any])?["formats"] as? [[String: Any]]
        else { return nil }
        var codecs: [Int: Set<VideoCodec>] = [:]
        var readyMP4IDs: [String] = []
        for format in formats {
            let height = (format["height"] as? NSNumber)?.intValue
            let codec: VideoCodec
            if let vcodec = (format["vcodec"] as? String)?.lowercased() {
                guard vcodec != "none" else { continue }
                codec = VideoCodec(ytDlp: vcodec)
            } else if isUnnamedMP4(format) {
                codec = .unnamedMP4
            } else {
                continue
            }
            if let height, height > 0 {
                codecs[height, default: []].insert(codec)
            } else if codec == .unnamedMP4, let id = format["format_id"] as? String, isSelectable(id) {
                readyMP4IDs.append(id)
            }
        }
        guard !codecs.isEmpty || !readyMP4IDs.isEmpty else { return nil }
        let heights = codecs.keys.sorted(by: >).map { height in
            let found = codecs[height] ?? []
            return HeightChoice(height: height, codec: VideoCodec.preference.first(where: found.contains) ?? .vp9)
        }
        return VideoFormats(heights: heights, readyMP4IDs: readyMP4IDs)
    }

    /// A format id safe to name in `-f`: no selector syntax in it.
    private static func isSelectable(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }

    /// A ready-made MP4 file the site names no codec for: an `mp4` over plain HTTP(S) whose
    /// codec fields are missing or null (not "none", which means no such stream).
    private static func isUnnamedMP4(_ format: [String: Any]) -> Bool {
        let unnamed = { (key: String) in format[key] == nil || format[key] is NSNull }
        let proto = (format["protocol"] as? String)?.lowercased()
        return (format["ext"] as? String)?.lowercased() == "mp4" && unnamed("vcodec") && unnamed("acodec")
            && (proto == nil || proto == "https" || proto == "http")
    }
}

/// What the metadata run found: the subtitle track and the heights; empty when it failed.
struct VideoProbe: Equatable, Sendable {
    var subtitleTrack: SubtitleTrack?
    var formats: VideoFormats?

    init(subtitleTrack: SubtitleTrack? = nil, formats: VideoFormats? = nil) {
        self.subtitleTrack = subtitleTrack
        self.formats = formats
    }

    static func parse(_ line: String) -> VideoProbe {
        VideoProbe(subtitleTrack: SubtitleTrack.choose(fromProbe: line), formats: VideoFormats.parse(fromProbe: line))
    }

    /// The quality picker's entries.
    var choices: [DownloadOptions.Quality] { formats?.choices ?? VideoFormats.fallbackChoices }
}

/// The one subtitle track in the video's original language, found by a quick metadata run
/// before the download. YouTube tags many translated auto-caption tracks "-orig" as well, so a
/// pattern such as ".*-orig" would fetch dozens of tracks.
struct SubtitleTrack: Equatable, Sendable {
    /// yt-dlp's language tag, e.g. "en-orig"; `--sub-langs` matches it whole.
    var code: String
    /// From `automatic_captions` (`--write-auto-subs`), else uploaded (fetched by `--embed-subs`).
    var automatic: Bool

    static let probeTag = "OVH-SUBS "

    /// Reads the probe's line. In order: an uploaded track in the video's language; the
    /// automatic "<language>-orig" track (the language's base too: "en-US" -> "en-orig"); with
    /// no language, the single automatic track named "(Original)". Anything else: nil, so no
    /// subtitles rather than many.
    static func choose(fromProbe line: String) -> SubtitleTrack? {
        guard line.hasPrefix(probeTag),
              let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(probeTag.count).utf8)),
              let info = object as? [String: Any]
        else { return nil }
        return choose(from: info)
    }

    /// The same choice from the metadata run's decoded fields.
    static func choose(from info: [String: Any]) -> SubtitleTrack? {
        let manual = (info["subtitles"] as? [String: Any]).map { Set($0.keys) } ?? []
        let automatic = info["automatic_captions"] as? [String: Any] ?? [:]
        let language = (info["language"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        if let language {
            if manual.contains(language) { return SubtitleTrack(code: language, automatic: false) }
            let base = language.split(separator: "-").first.map(String.init) ?? language
            for code in ["\(language)-orig", "\(base)-orig"] where automatic[code] != nil {
                return SubtitleTrack(code: code, automatic: true)
            }
            return nil
        }
        let originals = automatic.filter { _, formats in
            ((formats as? [[String: Any]]) ?? []).contains { ($0["name"] as? String)?.hasSuffix("(Original)") == true }
        }
        guard originals.count == 1, let code = originals.first?.key else { return nil }
        return SubtitleTrack(code: code, automatic: true)
    }
}

/// The last options used, preselected on the next card. Kept in memory only without `defaults`
/// (tests).
final class DownloadOptionsStore {
    private static let key = "shelf.downloadOptions"
    private let defaults: UserDefaults?
    private var memory = DownloadOptions()

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    var options: DownloadOptions {
        get {
            guard let defaults else { return memory }
            return defaults.data(forKey: Self.key)
                .flatMap { try? JSONDecoder().decode(DownloadOptions.self, from: $0) } ?? DownloadOptions()
        }
        set {
            memory = newValue
            defaults?.set(try? JSONEncoder().encode(newValue), forKey: Self.key)
        }
    }
}
