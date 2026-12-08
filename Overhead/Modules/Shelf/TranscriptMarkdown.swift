import Foundation

/// One line of a transcript: when it starts and its plain text.
struct TranscriptCue: Equatable, Sendable {
    var start: TimeInterval
    var text: String
}

/// What the transcript's header says about the video.
struct TranscriptHeader: Equatable, Sendable {
    var title: String
    var channel: String?
    var link: String
    /// The track's language, e.g. "en" (YouTube's "-orig" left out).
    var language: String
    /// Automatic captions rather than subtitles the uploader added.
    var automatic: Bool
}

enum TranscriptError: Error, Equatable {
    /// A subtitle format the transcript does not read (TTML, ASS and the like).
    case unreadable(String)
}

/// Turns a subtitle file into the Markdown transcript: a header for context, then one line
/// per cue, `[hh:mm:ss] text`, nothing else (the file is meant for an LLM).
enum TranscriptMarkdown {
    // MARK: Reading

    /// The latest start a cue may have: anything later (or not a finite number) is malformed
    /// and its cue is skipped.
    static let latestStart: TimeInterval = 100 * 24 * 3600

    /// A start in seconds when it is a finite number in range.
    private static func validStart(_ seconds: TimeInterval) -> TimeInterval? {
        seconds.isFinite && seconds >= 0 && seconds <= latestStart ? seconds : nil
    }

    /// By the file's extension: json3, else VTT or SRT.
    static func cues(fileAt url: URL, automatic: Bool) throws -> [TranscriptCue] {
        let data = try Data(contentsOf: url)
        switch url.pathExtension.lowercased() {
        case "json3": return try cues(json3: data, automatic: automatic)
        case "vtt", "srt": return cues(vtt: String(decoding: data, as: UTF8.self), automatic: automatic)
        case let other: throw TranscriptError.unreadable(other)
        }
    }

    /// YouTube's json3: one event per caption line, its words in `segs`; events holding only
    /// "\n" (appends between lines) or no `segs` (windows) carry no text. An uploaded track
    /// keeps every event, a line said twice included. Automatic captions drop only an event
    /// that repeats the line before in the same window while that line is still on screen.
    static func cues(json3 data: Data, automatic: Bool) throws -> [TranscriptCue] {
        let object = try JSONSerialization.jsonObject(with: data)
        let events = (object as? [String: Any])?["events"] as? [[String: Any]] ?? []
        var cues: [TranscriptCue] = []
        var last: (text: String, window: Int?, end: TimeInterval)?
        for event in events {
            guard let segs = event["segs"] as? [[String: Any]],
                  let start = validStart(((event["tStartMs"] as? NSNumber)?.doubleValue ?? 0) / 1000)
            else { continue }
            let text = cleanCaption(segs.compactMap { $0["utf8"] as? String }.joined())
            guard !text.isEmpty else { continue }
            let duration = (event["dDurationMs"] as? NSNumber)?.doubleValue ?? 0
            let window = (event["wWinId"] as? NSNumber)?.intValue
            if automatic, let last, last.text == text, last.window == window, start < last.end { continue }
            last = (text, window, start + (duration.isFinite && duration > 0 ? duration / 1000 : 0))
            cues.append(TranscriptCue(start: start, text: text))
        }
        return cues
    }

    /// VTT, or SRT (the same shape with a comma in the time). An uploaded track gives one line
    /// per cue. Automatic captions carry the previous cue's last lines at the top of the next
    /// one (the "rolling" lines): only that carried overlap is removed, so a new line that
    /// happens to repeat a carried one stays.
    static func cues(vtt text: String, automatic: Bool) -> [TranscriptCue] {
        // A nil start: a malformed timing line, whose cue is skipped.
        var blocks: [(start: TimeInterval?, lines: [String])] = []
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        func isTiming(_ row: String) -> Bool { row.contains("-->") }
        func isBoundary(_ index: Int) -> Bool {
            index == 0 || rows[index - 1].trimmingCharacters(in: .whitespaces).isEmpty
        }
        var inComment = false
        for (index, row) in rows.enumerated() {
            if isTiming(row) {
                inComment = false
                blocks.append((seconds(row.components(separatedBy: "-->")[0].trimmingCharacters(in: .whitespaces)), []))
                continue
            }
            // NOTE, STYLE and REGION blocks start after a blank row and end at an empty one.
            if inComment {
                if row.isEmpty { inComment = false }
                continue
            }
            if isBoundary(index), ["NOTE", "STYLE", "REGION"].contains(where: { row == $0 || row.hasPrefix($0 + " ") || row.hasPrefix($0 + "\t") }) {
                inComment = true
                continue
            }
            // A cue's text runs until the next timing line; blank rows inside it (YouTube's
            // auto-captions have them) do not end it. The row just before a timing line is
            // the next cue's identifier (SRT's number, an optional VTT id).
            if index + 1 < rows.count, isTiming(rows[index + 1]) { continue }
            guard !blocks.isEmpty else { continue }
            let line = cleanCaption(row)
            if !line.isEmpty { blocks[blocks.count - 1].lines.append(line) }
        }

        var cues: [TranscriptCue] = []
        var previous: [String] = []
        for block in blocks {
            var shown = block.lines
            if automatic, !block.lines.isEmpty {
                let carried = (0...min(previous.count, block.lines.count)).last { count in
                    previous.suffix(count).elementsEqual(block.lines.prefix(count))
                } ?? 0
                shown = Array(block.lines.dropFirst(carried))
                previous = block.lines
            }
            let text = shown.joined(separator: " ")
            guard let start = block.start, !text.isEmpty else { continue }
            cues.append(TranscriptCue(start: start, text: text))
        }
        return cues
    }

    /// "01:02:03.400", "02:03.400" or SRT's "01:02:03,400"; nil unless a valid start.
    private static func seconds(_ text: String) -> TimeInterval? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total: TimeInterval = 0
        for part in parts {
            guard part.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return validStart(total)
    }

    /// Subtitle markup only: WebVTT's tags (`<c>`, `<c.colorE5E5E5>`, `<i>`, `<b>`, `<u>`,
    /// `<v Name>`, `<ruby>`, `<rt>`, `<lang en>`) and inline timings (`<00:00:01.000>`), SRT's
    /// `<font ...>`, SSA's `{\an8}`. Anything else in angle brackets is text ("x < y").
    private static let subtitleTags = try! NSRegularExpression(
        pattern: #"</?(?:c|i|b|u|v|ruby|rt|lang|font)(?:[.\s][^<>]*)?>|<(?:\d+:)?\d{1,2}:\d{2}[.,]\d{3}>|\{\\[^}]*\}"#,
        options: [.caseInsensitive]
    )

    /// A caption's text: subtitle markup removed, character references decoded, spaces
    /// collapsed.
    static func cleanCaption(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let stripped = subtitleTags.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return collapse(decodeReferences(stripped))
    }

    /// A title or other metadata: only whitespace collapsed (yt-dlp gives it as plain text).
    static func cleanTitle(_ text: String) -> String { collapse(text) }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let references = try! NSRegularExpression(pattern: "&(#[0-9]{1,8}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]+);")
    private static let named: [String: String] = [
        "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&", "nbsp": "\u{00A0}", "lrm": "", "rlm": "",
    ]

    /// Named, decimal and hexadecimal references, in one pass: "&amp;lt;" becomes "&lt;".
    /// An unknown name or a number that is no Unicode scalar stays as written.
    private static func decodeReferences(_ text: String) -> String {
        let source = text as NSString
        var result = ""
        var cursor = 0
        for match in references.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let body = source.substring(with: match.range(at: 1))
            var decoded: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                decoded = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
            } else if body.hasPrefix("#") {
                decoded = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
            } else {
                decoded = named[body]
            }
            result += decoded ?? source.substring(with: match.range)
            cursor = match.range.location + match.range.length
        }
        return result + source.substring(from: cursor)
    }

    // MARK: Writing

    /// "hh:mm:ss", whole seconds.
    static func timestamp(_ seconds: TimeInterval) -> String {
        let whole = validStart(seconds).map { Int($0) } ?? 0
        return String(format: "%02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    static func render(header: TranscriptHeader, cues: [TranscriptCue]) -> String {
        var lines = ["# \(header.title)", ""]
        if let channel = header.channel, !channel.isEmpty { lines.append("- Channel: \(channel)") }
        if !header.link.isEmpty { lines.append("- Link: \(header.link)") }
        if !header.language.isEmpty { lines.append("- Language: \(header.language)") }
        lines.append("- Subtitles: \(header.automatic ? "auto-generated" : "uploaded")")
        lines.append("")
        lines += cues.map { "[\(timestamp($0.start))] \($0.text)" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "<title>.md" with path separators and colons turned into " - ", no leading dot, at most
    /// 200 bytes.
    static func fileName(title: String) -> String {
        var name = title.unicodeScalars.map { scalar -> String in
            if "/\\:".unicodeScalars.contains(scalar) { return " - " }
            if CharacterSet.controlCharacters.contains(scalar) { return " " }
            return String(scalar)
        }.joined()
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let first = name.first, first == "." || first == " " { name.removeFirst() }
        if name.isEmpty { name = "Transcript" }
        while name.utf8.count > 197 { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces) + ".md"
    }
}
