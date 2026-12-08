import Foundation

/// One JSON value, null included, so a partial update can say "this key is gone".
enum JSONValue: Decodable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    var number: Double? {
        if case .number(let value) = self { value } else { nil }
    }

    var bool: Bool? {
        switch self {
        case .bool(let value): value
        case .number(let value): value != 0
        default: nil
        }
    }
}

/// What one line of the adapter's stream meant.
enum AdapterLine: Equatable {
    /// Not a data line we understand; the state is unchanged.
    case skipped
    /// The merged state now: a track, or nil for nothing playing.
    case nowPlaying(NowPlaying?)
}

/// Reads `mediaremote-adapter stream --micros` output: one `{type, diff, payload}` object per
/// line. A diff payload merges into the last state (a null value removes its key); a full
/// payload replaces it. Pure, so it is tested.
struct AdapterStreamParser {
    private struct Envelope: Decodable {
        var type: String
        var diff: Bool?
        var payload: [String: JSONValue]
    }

    private var state: [String: JSONValue] = [:]
    /// Whether a full payload (or a `get` snapshot) set the state; diffs before it have nothing
    /// to merge into and are ignored rather than read as "nothing playing".
    private var hasBaseline = false
    private let decoder = JSONDecoder()

    /// Forget the merged state (the stream restarted and will send a full payload).
    mutating func reset() {
        state = [:]
        hasBaseline = false
    }

    /// One line of `get` output: the bare payload, or `null` for nothing playing. It replaces
    /// the merged state, so later stream diffs apply on top of it.
    mutating func consumeSnapshot(_ line: String) -> AdapterLine {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed == "null" {
            state = [:]
            hasBaseline = true
            return .nowPlaying(nil)
        }
        guard
            let data = trimmed.data(using: .utf8),
            let payload = try? decoder.decode([String: JSONValue].self, from: data)
        else { return .skipped }
        state = payload.filter { $0.value != .null }
        hasBaseline = true
        return .nowPlaying(Self.track(from: state))
    }

    mutating func consume(_ line: String) -> AdapterLine {
        guard
            let data = line.data(using: .utf8),
            let envelope = try? decoder.decode(Envelope.self, from: data),
            envelope.type == "data"
        else { return .skipped }

        if envelope.diff == true {
            guard hasBaseline else { return .skipped }
            for (key, value) in envelope.payload {
                if value == .null { state[key] = nil } else { state[key] = value }
            }
        } else {
            state = envelope.payload.filter { $0.value != .null }
            hasBaseline = true
        }
        return .nowPlaying(Self.track(from: state))
    }

    /// The adapter's mandatory keys are title, bundleIdentifier and playing; without them
    /// nothing is playing.
    private static func track(from payload: [String: JSONValue]) -> NowPlaying? {
        guard
            let title = payload["title"]?.string,
            let bundle = payload["bundleIdentifier"]?.string,
            let isPlaying = payload["playing"]?.bool
        else { return nil }

        let artwork = payload["artworkData"]?.string.flatMap {
            Data(base64Encoded: $0)
        }
        return NowPlaying(
            title: title,
            artist: payload["artist"]?.string,
            album: payload["album"]?.string,
            bundleIdentifier: bundle,
            artwork: artwork?.isEmpty == false ? artwork : nil,
            artworkMimeType: payload["artworkMimeType"]?.string,
            duration: seconds(payload["durationMicros"]),
            elapsed: seconds(payload["elapsedTimeMicros"]),
            playbackRate: payload["playbackRate"]?.number,
            timestamp: seconds(payload["timestampEpochMicros"]).map { Date(timeIntervalSince1970: $0) },
            isPlaying: isPlaying,
            shuffle: shuffle(payload["shuffleMode"]?.number),
            supportedCommands: commands(payload["supportedCommands"])
        )
    }

    /// The enabled entries of the adapter's `supportedCommands` list, by id.
    private static func commands(_ value: JSONValue?) -> Set<Int>? {
        guard case .array(let entries)? = value else { return nil }
        return Set(entries.compactMap { entry -> Int? in
            guard case .object(let fields) = entry, let id = fields["id"]?.number else { return nil }
            if case .bool(false)? = fields["enabled"] { return nil }
            return Int(id)
        })
    }

    /// Microseconds to seconds; a negative or non-finite value (upstream issue #28) is unknown.
    private static func seconds(_ value: JSONValue?) -> TimeInterval? {
        guard let micros = value?.number, micros.isFinite, micros >= 0 else { return nil }
        return micros / 1_000_000
    }

    /// MediaRemote's shuffle modes: 1 off, 2 albums, 3 tracks.
    private static func shuffle(_ mode: Double?) -> NowPlaying.Shuffle {
        switch mode {
        case 1: .off
        case 2: .albums
        case 3: .tracks
        default: .unknown
        }
    }
}

/// Splits a byte stream into lines, keeping a partial line (or a split UTF-8 character) for the
/// next chunk. Empty lines are dropped.
struct LineSplitter {
    private var buffer = Data()

    mutating func append(_ chunk: Data) -> [String] {
        buffer.append(chunk)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer = Data(buffer[buffer.index(after: newline)...])
            if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
        }
        return lines
    }
}

extension NowPlayingCommand {
    /// The adapter's arguments after the script and framework paths. MediaRemote command ids
    /// from the pinned upstream source (src/private/MediaRemote.h) and the script's help
    /// ("kMRPlay = 0"): 0 play, 1 pause, 4 next track, 5 previous track; shuffle modes 1 off,
    /// 3 tracks.
    /// The MRCommand id the player must list for this command.
    var commandID: Int {
        switch self {
        case .play: 0
        case .pause: 1
        case .next: 4
        case .previous: 5
        case .setShuffle: 26
        case .seek: 24
        }
    }

    var adapterArguments: [String] {
        switch self {
        case .play: ["send", "0"]
        case .pause: ["send", "1"]
        case .next: ["send", "4"]
        case .previous: ["send", "5"]
        case .setShuffle(let on): ["shuffle", on ? "3" : "1"]
        // The script's `seek` takes the position in microseconds.
        case .seek(let seconds): ["seek", String(Int((max(seconds, 0) * 1_000_000).rounded()))]
        }
    }
}
