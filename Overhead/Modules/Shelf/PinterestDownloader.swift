import Foundation
import os

/// Saves a Pinterest pin into `folder`: its files fetched over plain HTTPS, named
/// `<title> - <pin id>[ - NN].<ext>`; an HLS-only video through yt-dlp. A pin that cannot be
/// read (or a video with no usable file) goes to yt-dlp as its pin page; a gone pin fails.
/// A pin of several files reports each but the last as `saved`, the last as `finished`.
@MainActor
final class PinterestDownloader: VideoDownloading {
    static let notFoundReason = "This pin is gone or private"
    static let notAPinReason = "This link does not lead to a pin"
    static let rateLimitedReason = "Pinterest asks to wait: retry in a minute"
    static let noFilesReason = "Could not save this pin's files"

    private let folder: URL
    private let resolver: PinterestResolver
    private let http: any PinterestHTTP
    private let makeFallback: @MainActor (URL) -> any VideoDownloading
    private var work: Task<Void, Never>?
    /// yt-dlp, for the whole pin or for one stream of it.
    private var fallback: (any VideoDownloading)?
    private var isCancelled = false
    private var shownFraction: Double = -1

    private nonisolated static let logger = Logger(subsystem: "Overhead", category: "Shelf")

    init(
        folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
        resolver: PinterestResolver = PinterestResolver(),
        http: any PinterestHTTP = URLSessionPinterestHTTP.shared,
        makeFallback: @escaping @MainActor (URL) -> any VideoDownloading = { YtDlpDownloader(folder: $0) }
    ) {
        self.folder = folder
        self.resolver = resolver
        self.http = http
        self.makeFallback = makeFallback
    }

    var isRunning: Bool { work != nil || fallback?.isRunning == true }

    /// The files are fetched without tools; yt-dlp's own check runs only if it is needed.
    var missingTools: String? { nil }

    func start(_ link: URL, options: DownloadOptions, probe _: VideoProbe, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard !isRunning else { return }
        isCancelled = false
        shownFraction = -1
        work = Task { [weak self] in
            await self?.run(link, options: options, onEvent: onEvent)
            self?.work = nil
        }
    }

    func cancel() {
        isCancelled = true
        work?.cancel()
        fallback?.cancel()
    }

    /// Waits until the work of `start` is done (a whole-pin yt-dlp run may go on).
    func settle() async { await work?.value }

    private func run(_ link: URL, options: DownloadOptions, onEvent: @escaping @MainActor (DownloadEvent) -> Void) async {
        do {
            try checkCancelled()
            let id = try await resolver.pinID(for: link)
            let pin: PinterestPin
            do {
                pin = try await resolver.resolve(id)
            } catch PinterestError.unreadable {
                try checkCancelled()
                Self.logger.error("Pinterest pin \(id, privacy: .public) unreadable: handing it to yt-dlp")
                handOver(PinterestLink.pinPage(id), options: options, onEvent: onEvent)
                return
            }
            try checkCancelled()
            onEvent(.info(VideoInfo(id: id, title: pin.title.isEmpty ? nil : pin.title)))
            guard !pin.items.isEmpty else {
                // A video with no usable file: yt-dlp may still find it; never its cover.
                handOver(PinterestLink.pinPage(id), options: options, onEvent: onEvent)
                return
            }
            try await save(pin, onEvent: onEvent)
        } catch {
            if isCancelled || error is CancellationError {
                onEvent(.cancelled)
                return
            }
            let reason = switch error as? PinterestError {
            case .notFound?: Self.notFoundReason
            case .notAPin?: Self.notAPinReason
            case .rateLimited?: Self.rateLimitedReason
            default: Self.noFilesReason
            }
            Self.logger.error("Pinterest download failed: \(String(describing: error), privacy: .public)")
            onEvent(.failed(DownloadFailure(reason)))
        }
    }

    private func checkCancelled() throws {
        if isCancelled || Task.isCancelled { throw CancellationError() }
    }

    /// The whole pin goes to yt-dlp; its events reach the card as they are.
    private func handOver(_ page: URL, options: DownloadOptions, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        let downloader = makeFallback(folder)
        fallback = downloader
        downloader.start(page, options: options, probe: VideoProbe(), onEvent: onEvent)
    }

    /// Every file into a private job folder beside the destination, then published under the
    /// pin's name; a file that fails leaves the others saved.
    private func save(_ pin: PinterestPin, onEvent: @escaping @MainActor (DownloadEvent) -> Void) async throws {
        let job = folder.appendingPathComponent(MP4Conversion.jobPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        } catch {
            onEvent(.failed(DownloadFailure("Couldn't write to \(folder.lastPathComponent)")))
            return
        }
        DownloadJobFolders.register(job)
        defer {
            try? FileManager.default.removeItem(at: job)
            DownloadJobFolders.unregister(job)
        }
        let count = pin.items.count
        var pending: URL?
        var failures: [String] = []
        for (index, item) in pin.items.enumerated() {
            try checkCancelled()
            do {
                let (file, ext) = item.isStream
                    ? try await stream(item.url, into: job, index: index, count: count)
                    : try await fetch(item, into: job, index: index, count: count, onEvent: onEvent)
                try checkCancelled()
                let base = PinterestNames.base(title: pin.title, pinID: pin.id, index: index, count: count)
                let saved = try ConversionPublisher.publish(file, into: folder, base: base, suffix: "", ext: ext)
                if let pending { onEvent(.saved(pending)) }
                pending = saved
            } catch {
                try checkCancelled()
                failures.append("\(item.url.absoluteString): \(error)")
            }
        }
        if let pending {
            if !failures.isEmpty {
                Self.logger.error("Pinterest pin \(pin.id, privacy: .public): \(failures.count) of \(count) files failed:\n\(failures.joined(separator: "\n"), privacy: .public)")
            }
            onEvent(.finished(pending))
        } else {
            onEvent(.failed(DownloadFailure(reason: Self.noFilesReason, detail: failures.joined(separator: "\n"))))
        }
    }

    /// One file over HTTPS, trying the picture's other names when Pinterest refuses one.
    private func fetch(
        _ item: PinterestMediaItem, into job: URL, index: Int, count: Int,
        onEvent: @escaping @MainActor (DownloadEvent) -> Void
    ) async throws -> (URL, String) {
        var last: any Error = PinterestHTTPStatus(code: 0)
        for (attempt, candidate) in PinterestMedia.candidates(for: item.url).enumerated() {
            let file = job.appendingPathComponent("item-\(index)-\(attempt)")
            do {
                try await http.download(candidate, to: file) { [weak self] done, total in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.progressed(done: done, total: total, index: index, count: count, onEvent: onEvent)
                        }
                    }
                }
                return (file, PinterestNames.fileExtension(candidate, kind: item.kind))
            } catch let status as PinterestHTTPStatus where [403, 404, 410].contains(status.code) {
                last = status
            }
        }
        throw last
    }

    private func progressed(done: Int64, total: Int64?, index: Int, count: Int, onEvent: @MainActor (DownloadEvent) -> Void) {
        guard work != nil, !isCancelled else { return }
        let part = total.map { $0 > 0 ? min(Double(done) / Double($0), 1) : 0 } ?? 0
        let fraction = (Double(index) + part) / Double(count)
        guard fraction - shownFraction >= 0.01 || shownFraction < 0 else { return }
        shownFraction = fraction
        onEvent(.progress(fraction, size: count == 1 ? total : nil))
    }

    /// An HLS stream through yt-dlp into the job folder; the MP4 it made.
    private func stream(_ url: URL, into job: URL, index: Int, count: Int) async throws -> (URL, String) {
        let downloader = makeFallback(job)
        fallback = downloader
        defer { fallback = nil }
        let once = Once()
        let file: URL = try await withCheckedThrowingContinuation { continuation in
            downloader.start(url, options: DownloadOptions(), probe: VideoProbe()) { event in
                switch event {
                case let .finished(file): once.run { continuation.resume(returning: file) }
                case let .failed(failure): once.run { continuation.resume(throwing: StreamFailure(failure: failure)) }
                case .cancelled: once.run { continuation.resume(throwing: CancellationError()) }
                case .info, .progress, .saved: break
                }
            }
        }
        let ext = file.pathExtension.lowercased()
        return (file, ext.isEmpty ? "mp4" : ext)
    }

    private struct StreamFailure: Error {
        var failure: DownloadFailure
    }

    /// Resumes a continuation only once, whatever the downloader sends after its end.
    @MainActor
    private final class Once {
        private var done = false
        func run(_ work: () -> Void) {
            guard !done else { return }
            done = true
            work()
        }
    }
}

/// File names of a pin's files: `<title> - <pin id>[ - NN]`, or `Pinterest <pin id>[ - NN]`
/// for an untitled pin, sanitised like the Shelf's transcript names.
enum PinterestNames {
    static let maxBytes = 200

    static func base(title: String, pinID: String, index: Int, count: Int) -> String {
        let number = count > 1 ? " - " + String(format: "%02d", index + 1) : ""
        var clean = sanitize(title)
        guard !clean.isEmpty else { return "Pinterest \(pinID)\(number)" }
        let tail = " - \(pinID)\(number)"
        while clean.utf8.count + tail.utf8.count > maxBytes { clean.removeLast() }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return clean.isEmpty ? "Pinterest \(pinID)\(number)" : clean + tail
    }

    /// The saved URL's extension; else mp4 for a video, gif for a GIF, jpg for a picture.
    static func fileExtension(_ url: URL, kind: PinterestMediaKind) -> String {
        let ext = url.pathExtension.lowercased()
        if (2...5).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { return ext }
        switch kind {
        case .video: return "mp4"
        case .gif: return "gif"
        case .image: return "jpg"
        }
    }

    /// Path separators and colons become " - ", control characters spaces; runs of spaces
    /// fold; no leading dot or space.
    private static func sanitize(_ title: String) -> String {
        var name = title.unicodeScalars.map { scalar -> String in
            if "/\\:".unicodeScalars.contains(scalar) { return " - " }
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { return " " }
            return String(scalar)
        }.joined()
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let first = name.first, first == "." || first == " " { name.removeFirst() }
        return name.trimmingCharacters(in: .whitespaces)
    }
}
