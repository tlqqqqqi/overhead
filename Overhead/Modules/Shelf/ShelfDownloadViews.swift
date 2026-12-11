import AppKit
import SwiftUI

/// Card layout (DESIGN.md: 4 pt spacing scale, concentric radii, type scale).
enum ShelfCardLook {
    static let height: CGFloat = 64
    /// A choosing card: the title row, 4 pt, then a row of small controls.
    static let choosingHeight: CGFloat = 88
    static let padding: CGFloat = 8
    static let radius: CGFloat = 16
    /// The video tile, 16:10 like a thumbnail; radius = card radius - padding.
    static let tile = CGSize(width: 76, height: 48)
    static let tileRadius: CGFloat = 8
    static let button: CGFloat = 28
    /// A watch link's "Whole playlist" switch: a 20 pt line and 4 pt above it.
    static let switchRow: CGFloat = 24
    /// A playlist's queued videos as one row.
    static let summaryHeight: CGFloat = 28
}

/// "Video link detected": the clipboard held a video link when the panel opened.
struct LinkOfferCard: View {
    let module: ShelfModule
    let offer: LinkOffer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: offer.link.map(VideoLink.isPlaylistPage) == true ? ShelfSymbols.playlist : ShelfSymbols.video)
                .font(.system(size: 15, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Palette.download)
                .frame(width: 40, height: 40)
                .background(Palette.fill(Palette.download), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.link.map(VideoLink.isPlaylistPage) == true ? "Playlist link detected"
                    : offer.link.map(VideoLink.prefersAudio) == true ? "Track link detected" : "Video link detected")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(offer.host ?? "Copied link")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            CardButton(
                symbol: ShelfSymbols.startDownload,
                label: offer.link.map(VideoLink.prefersAudio) == true ? "Download the audio" : "Download the video",
                prominent: true
            ) {
                module.downloadOffer()
            }
            CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissOffer() }
        }
        .cardFrame()
        .accessibilityElement(children: .contain)
    }
}

/// One download: choosing its options, running, failed or just finished.
struct DownloadCardView: View {
    let module: ShelfModule
    let card: DownloadCard
    /// Opens the full error text in the tab.
    var showDetail: (DownloadCard) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if card.isChoosing {
            VStack(alignment: .leading, spacing: 4) {
                mainRow
                    .frame(height: ShelfCardLook.height - 2 * ShelfCardLook.padding)
                if card.showsPlaylistSwitch, let playlist = card.playlist {
                    PlaylistSwitchRow(count: playlist.entries.count, isOn: Binding(
                        get: { card.wholePlaylist },
                        set: { module.setWholePlaylist(card.id, $0) }
                    ))
                }
                DownloadOptionsRow(options: Binding(
                    get: { card.options },
                    set: { module.setOptions(card.id, $0) }
                ), choices: card.qualityChoices, formats: card.wholePlaylist ? nil : card.probe?.formats,
                checking: card.wholePlaylist ? card.playlistState == .loading : card.probe == nil,
                isCeiling: card.wholePlaylist, audioOnly: streamed != nil)
            }
            .animation(ShelfMotion.content(reduced: reduceMotion), value: card.options.kind)
            .animation(ShelfMotion.content(reduced: reduceMotion), value: card.wholePlaylist)
            .cardFrame(height: ShelfCardLook.choosingHeight + (card.showsPlaylistSwitch ? ShelfCardLook.switchRow : 0))
            .accessibilityElement(children: .contain)
        } else {
            mainRow
                .cardFrame()
                .accessibilityElement(children: .contain)
        }
    }

    private var mainRow: some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                if card.failure?.fix == nil {
                    Text(shownTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(shownTitle)
                }
                lines
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
    }

    /// A whole-playlist card is about the playlist: its title, cover and count.
    private var isPlaylistCard: Bool { card.isChoosing && card.wholePlaylist }

    /// A Spotify or Yandex Music track's search for its YouTube Music match.
    private var streamed: TrackCardState? { card.isChoosing ? module.trackCard(card.id) : nil }

    private var shownTitle: String {
        if let streamed { return streamed.track?.title ?? "\(card.site) track" }
        guard isPlaylistCard else { return card.displayTitle }
        return card.playlist?.title ?? "YouTube playlist"
    }

    private var shownThumbnail: URL? { isPlaylistCard ? card.playlist?.thumbnail : card.thumbnail }

    /// "12 videos, 2 unavailable, 3 already on the shelf".
    static func playlistLine(_ info: PlaylistInfo, alreadyOnBoard: Int) -> String {
        let count = info.entries.count
        var parts = ["\(count) \(count == 1 ? "video" : "videos")"]
        if info.unavailable > 0 { parts.append("\(info.unavailable) unavailable") }
        if alreadyOnBoard > 0 { parts.append("\(alreadyOnBoard) already on the shelf") }
        return parts.joined(separator: ", ")
    }

    // MARK: Tile

    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: ShelfCardLook.tileRadius, style: .continuous)
                .fill(.fill.quaternary)
            if let thumbnail = shownThumbnail {
                AsyncImage(url: thumbnail) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    tileSymbol
                }
            } else {
                tileSymbol
            }
            if shownThumbnail != nil, card.failure != nil {
                Color.black.opacity(0.5)
                tileSymbol
            }
        }
        .frame(width: ShelfCardLook.tile.width, height: ShelfCardLook.tile.height)
        .clipShape(RoundedRectangle(cornerRadius: ShelfCardLook.tileRadius, style: .continuous))
        .onDrag {
            card.file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider()
        }
        .help(card.file == nil ? "" : "Drag the video out")
    }

    @ViewBuilder private var tileSymbol: some View {
        switch card.phase {
        case .choosing, .queued, .running:
            Image(systemName: isPlaylistCard ? ShelfSymbols.playlist : ShelfSymbols.video)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.download)
        case .failed:
            Image(systemName: ShelfSymbols.problem)
                .font(.system(size: 17, weight: .semibold))
                .symbolRenderingMode(.multicolor)
                .foregroundStyle(Palette.warning)
        case .finished:
            Image(systemName: ShelfSymbols.downloaded)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.green)
        }
    }

    // MARK: Lines

    @ViewBuilder private var lines: some View {
        switch card.phase {
        case .choosing where isPlaylistCard:
            playlistLines
        case .choosing where streamed != nil:
            streamedLines
        case .choosing:
            Text(card.site)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case let .running(progress, size):
Text(card.options.kind == .transcript
                ? "\(card.site) \u{00B7} Fetching subtitles"
                : Self.runningLine(site: card.site, progress: progress, size: size, converting: card.converting))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            CardProgressBar(progress: progress, size: size, converting: card.converting)
        case .queued:
            Text("\(card.site) \u{00B7} Queued")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case let .failed(failure):
            if failure.fix == .fullDiskAccess {
                // The fix is the subject here: the reason takes the title's place, on up to two
                // lines, with the one thing to do after switching it on.
                Text(failure.reason)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.warning)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("\(card.displayTitle): \(failure.reason)")
                Text("Then quit and reopen Overhead")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(card.site)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(failure.reason)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.warning)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failure.reason)
            }
        case .finished:
            Text(card.site)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(Self.savedLine(kind: card.options.kind, inPlaylist: card.group != nil))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// The playlist card's second line: reading, the count, or why there is nothing to start.
    @ViewBuilder private var playlistLines: some View {
        switch card.playlistState {
        case let .failed(failure):
            warningLine(failure.reason)
        case .empty:
            warningLine("No videos to download")
        case let .ready(info):
            Text("\(card.site) \u{00B7} \(Self.playlistLine(info, alreadyOnBoard: module.alreadyOnBoard(info)))")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let notice = card.notice { warningLine(notice) }
        case .loading, nil:
            Text("\(card.site) \u{00B7} Reading the playlist")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// The service, then the match to confirm, the search under way, or why there is none.
    @ViewBuilder private var streamedLines: some View {
        Text(card.site)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        switch streamed?.phase {
        case let .found(match)?:
            Text(match.line)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(match.line)
        case let .failed(reason)?:
            warningLine(reason)
        case .finding?, nil:
            Text("Finding on YouTube Music")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func warningLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.warning)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(text)
    }

    /// "YouTube · 42% of 56 MB", "YouTube · Starting" before the first byte, "YouTube ·
    /// Finishing 56 MB" while yt-dlp merges and embeds (no fraction once the size is known);
    /// then, for a VP9 video, "Instagram · Converting to MP4, 42%".
    static func runningLine(site: String, progress: Double?, size: Int64?, converting: Bool = false) -> String {
        if converting {
            guard let progress else { return "\(site) \u{00B7} Converting to MP4" }
            return "\(site) \u{00B7} Converting to MP4, \(ShelfModule.percent(progress))"
        }
        guard let progress else {
            guard let size else { return "\(site) \u{00B7} Starting" }
            return "\(site) \u{00B7} Finishing \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
        }
        let percent = ShelfModule.percent(progress)
        guard let size else { return "\(site) \u{00B7} \(percent)" }
        return "\(site) \u{00B7} \(percent) of \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    // MARK: Actions

    /// A finished card's second line: where the file went.
    static func savedLine(kind: DownloadOptions.Kind, inPlaylist: Bool) -> String {
        let place = inPlaylist ? "In the playlist's folder in Downloads" : "In Downloads and on the shelf"
        return kind == .transcript ? "Saved \u{00B7} \(place)" : place
    }

    /// The download button's label for the chosen kind.
    static func startLabel(_ kind: DownloadOptions.Kind, playlist: Bool) -> String {
        switch kind {
        case .video: playlist ? "Download the playlist" : "Download the video"
        case .audio: playlist ? "Download the playlist's audio" : "Download the audio"
        case .transcript: playlist ? "Save the playlist's transcripts" : "Save the transcript"
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch card.phase {
            case .choosing where isPlaylistCard:
                switch card.playlistState {
                case .failed?:
                    CardButton(symbol: ShelfSymbols.retry, label: "Read the playlist again", prominent: true) {
                        module.retryPlaylist(card.id)
                    }
                case .empty?:
                    EmptyView()
                default:
                    CardButton(
                        symbol: ShelfSymbols.startDownload,
                        label: Self.startLabel(card.options.kind, playlist: true),
                        prominent: true
                    ) { module.startCard(card.id) }
                    .disabled(card.playlist == nil)
                }
                CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissCard(card.id) }
            case .choosing:
                CardButton(
                    symbol: ShelfSymbols.startDownload,
                    label: Self.startLabel(card.options.kind, playlist: false),
                    prominent: true
                ) { module.startCard(card.id) }
                // A streamed track downloads only once its match is on the card.
                .disabled(streamed.map { $0.match == nil } ?? false)
                CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissCard(card.id) }
            case .running, .queued:
                CardButton(symbol: ShelfSymbols.remove, label: "Cancel the download") { module.cancelDownload(card.id) }
            case let .failed(failure):
                if let fix = failure.fix {
                    SettingsCapsule { module.openFix(fix) }
                } else {
                    CardButton(symbol: ShelfSymbols.info, label: "Show the full error") { showDetail(card) }
                    CardButton(symbol: ShelfSymbols.retry, label: "Try again", prominent: true) { module.retry(card.id) }
                }
                CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissCard(card.id) }
            case .finished:
                CardButton(symbol: ShelfSymbols.reveal, label: "Show in Finder") { module.reveal(card.id) }
                CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissCard(card.id) }
            }
        }
    }
}

/// A choosing card's options: Video or Audio, then quality and subtitles, or the audio format.
/// System controls at the small size (DESIGN.md, Toggles and controls).
struct DownloadOptionsRow: View {
    @Binding var options: DownloadOptions
    /// Auto alone while the metadata run is under way, then the video's heights.
    var choices: [DownloadOptions.Quality] = VideoFormats.fallbackChoices
    var formats: VideoFormats?
    var checking = false
    /// A playlist's picker: each height is the most a video gets.
    var isCeiling = false
    /// Audio is the only kind (a Spotify or Yandex Music track): the Video/Audio switch is not shown.
    var audioOnly = false

    /// "2160p 4K · MP4", "1080p HD · MP4", "720p · MP4": every height ends as an MP4 (a VP9
    /// one is converted); the ready-made file is "MP4"; a ceiling reads "Up to 1080p HD · MP4".
    /// `compact` 1 drops " · MP4", 2 also the HD/4K badge, for a row that does not fit.
    static func label(
        _ quality: DownloadOptions.Quality, formats: VideoFormats?, isCeiling: Bool = false, compact: Int = 0
    ) -> String {
        var text = isCeiling && quality != .auto ? "Up to \(quality.title)" : quality.title
        if compact < 2, let badge = quality.badge { text += " \(badge)" }
        if compact < 1, case .height = quality { text += " \u{00B7} MP4" }
        return text
    }

    /// The fullest labels that fit the card's width.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: 0)
            row(compact: 1)
            row(compact: 2)
        }
        .controlSize(.small)
        .frame(height: 20)
    }

    private func row(compact: Int) -> some View {
        HStack(spacing: 12) {
            if !audioOnly {
                Picker("Download", selection: $options.kind) {
                    ForEach(DownloadOptions.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Download the video, its audio or its transcript")
            }
            switch options.kind {
            case .video:
                Picker("Quality", selection: $options.quality) {
                    // The remembered height stays selectable until the run answers.
                    ForEach(choices.contains(options.quality) ? choices : choices + [options.quality], id: \.self) {
                        Text(Self.label($0, formats: formats, isCeiling: isCeiling, compact: compact)).tag($0)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Video quality")
                .transition(.opacity)
                if checking {
                    ProgressView()
                        .controlSize(.mini)
                        .help(isCeiling ? "Reading the playlist" : "Reading the video's qualities")
                        .transition(.opacity)
                }
                Toggle("Subtitles", isOn: $options.subtitles)
                    .toggleStyle(.switch)
                    .font(.system(size: 12))
                    .fixedSize()
                    // The panel never becomes key, so a switch draws inactive grey and on looks
                    // like off; the card's controls are drawn as in an active window instead.
                    .environment(\.appearsActive, true)
                    .tint(.accentColor)
                    .help("Embed subtitles in the video's original language")
                    .accessibilityLabel("Embed subtitles in the video's language")
                    .transition(.opacity)
            case .audio:
                Picker("Format", selection: $options.audioFormat) {
                    ForEach(DownloadOptions.AudioFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Audio format")
                .transition(.opacity)
            case .transcript:
                Text("Subtitles as Markdown")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("The video's subtitles in its original language, saved as a .md file")
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A watch link's "Whole playlist" switch, off until the user turns it on.
struct PlaylistSwitchRow: View {
    let count: Int
    @Binding var isOn: Bool

    var body: some View {
        Toggle("Whole playlist (\(count) \(count == 1 ? "video" : "videos"))", isOn: $isOn)
            .toggleStyle(.switch)
            .font(.system(size: 12))
            .controlSize(.small)
            .fixedSize()
            // As the subtitles switch: drawn as in an active window, so on reads as on.
            .environment(\.appearsActive, true)
            .tint(.accentColor)
            .help("Download every video of the playlist instead of this one")
            .frame(height: 20)
    }
}

/// A playlist's queued videos as one row: how many wait, and whether the playlist is paused
/// after a cookie or bot-check failure.
struct QueuedGroupRow: View {
    let group: DownloadBoard.QueuedGroup

    static func text(_ group: DownloadBoard.QueuedGroup) -> String {
        group.paused
            ? "\(group.count) waiting from \(group.title), paused"
            : "\(group.count) more queued from \(group.title)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: group.paused ? ShelfSymbols.paused : ShelfSymbols.queued)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(group.paused ? AnyShapeStyle(Palette.warning) : AnyShapeStyle(.secondary))
                .frame(width: 16)
            Text(Self.text(group))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: ShelfCardLook.summaryHeight)
        .frame(maxWidth: .infinity)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: ShelfCardLook.summaryHeight / 2, style: .continuous))
        .help(group.paused ? "Retry the failed video to go on with the playlist" : Self.text(group))
        .accessibilityElement(children: .combine)
    }
}

/// What the download bar shows for a running card. One track for the whole run: starting
/// and finishing sweep a segment, the bytes fill it; a mode change cross-fades the two layers
/// and the fill grows from where it was, so nothing pops in.
struct ProgressBarLook: Equatable {
    /// The fill's width, 0-1.
    var fill: Double
    var fillOpacity: Double
    var sweepOpacity: Double

    init(fill: Double, fillOpacity: Double, sweepOpacity: Double) {
        self.fill = fill
        self.fillOpacity = fillOpacity
        self.sweepOpacity = sweepOpacity
    }

    /// `progress` nil with no size: starting; nil with a size: finishing (merging); else the
    /// fraction.
    init(progress: Double?, size: Int64?) {
        if let progress {
            self.init(fill: min(max(progress, 0), 1), fillOpacity: 1, sweepOpacity: 0)
        } else if size != nil {
            // Finishing: the bytes are all in; the full fill dims under the sweep.
            self.init(fill: 1, fillOpacity: 0.35, sweepOpacity: 1)
        } else {
            // Starting: the fill waits at zero, unseen, to grow from there.
            self.init(fill: 0, fillOpacity: 0, sweepOpacity: 1)
        }
    }
}

/// The 4 pt download bar (DESIGN.md, Progress) in the download hue, filled to the real
/// fraction. While the amount is unknown a short segment sweeps along the track: a full or
/// pulsing full-width bar read as "already done". Both layers always exist,
/// so a change of mode animates instead of swapping views.
struct CardProgressBar: View {
    let progress: Double?
    var size: Int64?
    var converting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var look: ProgressBarLook { ProgressBarLook(progress: progress, size: size) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.fill.quaternary)
                Capsule()
                    .fill(Palette.download)
                    .frame(width: max(4, proxy.size.width * look.fill))
                    .opacity(look.fillOpacity)
                Group {
                    if reduceMotion {
                        Capsule()
                            .fill(Palette.download.opacity(0.6))
                            .frame(width: proxy.size.width * SweepingSegment.length)
                    } else {
                        TimelineView(.animation(paused: look.sweepOpacity == 0)) { timeline in
                            let x = SweepingSegment.offset(at: timeline.date.timeIntervalSinceReferenceDate, width: proxy.size.width)
                            Capsule()
                                .fill(Palette.download.opacity(0.8))
                                .frame(width: proxy.size.width * SweepingSegment.length)
                                .offset(x: x)
                        }
                    }
                }
                .opacity(look.sweepOpacity)
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
        .padding(.top, 4)
        .animation(ShelfMotion.content(reduced: reduceMotion), value: look)
        .accessibilityElement()
        .accessibilityLabel(converting ? "Converting to MP4" + (progress.map { ", \(ShelfModule.percent($0))" } ?? "")
            : progress.map { "Downloading, \(ShelfModule.percent($0))" }
            ?? (size == nil ? "Starting the download" : "Finishing the download"))
    }
}

/// The indeterminate segment: a quarter of the track, crossing it every 1.4 s.
enum SweepingSegment {
    static let length = 0.25
    static let period = 1.4

    /// The segment's leading edge: from just off the left end to just off the right.
    static func offset(at time: TimeInterval, width: CGFloat) -> CGFloat {
        let phase = time.truncatingRemainder(dividingBy: period) / period
        let segment = width * length
        return -segment + (width + segment) * phase
    }
}

/// The Full Disk Access fix: the one prominent button on its card.
private struct SettingsCapsule: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Open Settings")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.download)
                .padding(.horizontal, 12)
                .frame(height: ShelfCardLook.button)
                .background(Palette.fill(Palette.download), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Open Privacy & Security > Full Disk Access, then reopen Overhead")
        .accessibilityLabel("Open Full Disk Access settings")
    }
}

/// A round 28 pt card button: neutral, or the card's one prominent action in the download hue.
struct CardButton: View {
    let symbol: String
    let label: String
    var prominent = false
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(foreground)
                .frame(width: ShelfCardLook.button, height: ShelfCardLook.button)
                .background(background, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(label)
    }

    private var foreground: AnyShapeStyle {
        guard isEnabled else { return AnyShapeStyle(.tertiary) }
        return prominent ? AnyShapeStyle(Palette.download) : AnyShapeStyle(isHovered ? .primary : .secondary)
    }

    private var background: AnyShapeStyle {
        if prominent { return AnyShapeStyle(Palette.fill(Palette.download).opacity(isHovered && isEnabled ? 1.5 : 1)) }
        return isHovered && isEnabled ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary)
    }
}

private struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

extension View {
    /// A card: `surface` fill, radius 16, 8 padding, fixed height.
    func cardFrame(height: CGFloat = ShelfCardLook.height) -> some View {
        padding(ShelfCardLook.padding)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background(.fill.quinary, in: RoundedRectangle(cornerRadius: ShelfCardLook.radius, style: .continuous))
    }
}

/// yt-dlp's full error text, in place of the tiles; the panel never takes focus, so the text
/// is copied with a button rather than selected.
struct DownloadDetailView: View {
    let card: DownloadCard
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(card.displayTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                ShelfIconButton(symbol: ShelfSymbols.copy, label: "Copy the error text") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(card.failure?.detail ?? "", forType: .string)
                }
                ShelfIconButton(symbol: ShelfSymbols.remove, label: "Close") { close() }
            }
            ScrollView {
                Text(card.failure?.detail ?? "")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

/// Recent downloads as its own screen, in place of the whole Shelf tab: Back, the title,
/// then what, where from, how it ended, when (the header follows System's detail screens).
struct RecentDownloadsScreen: View {
    let records: [DownloadRecord]
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                IconButton(symbol: "chevron.left", label: "Back to the shelf", action: back)
                Image(systemName: ShelfSymbols.history)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.shelf)
                Text("Recent downloads")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .frame(height: ShelfModule.historyHeaderHeight - 8)
            .padding(.bottom, 8)
            if records.isEmpty {
                Text("No downloads yet")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(records) { HistoryRow(record: $0) }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct HistoryRow: View {
    let record: DownloadRecord
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(record.title)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(record.site)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            Text(record.date, format: .relative(presentation: .named))
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .frame(height: ShelfModule.historyRowHeight)
        .background(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(record.title), \(record.site), \(resultName)")
    }

    private var symbol: String {
        switch record.result {
        case .finished: ShelfSymbols.downloaded
        case .failed: ShelfSymbols.problem
        case .cancelled: ShelfSymbols.cancelled
        }
    }

    private var tint: Color {
        switch record.result {
        case .finished: .green
        case .failed: Palette.warning
        case .cancelled: .secondary
        }
    }

    private var resultName: String {
        switch record.result {
        case .finished: "downloaded"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }
}
