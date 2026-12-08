import Foundation
import Observation
import SwiftUI

/// Where a finished conversion's result joins the shelf: as a linked item, so removing it
/// from the shelf never deletes the saved file.
protocol ShelfLinking: AnyObject {
    @discardableResult
    func addLink(_ url: URL, source: ShelfItem.Source) throws -> ShelfItem
}

extension ShelfStore: ShelfLinking {}

/// How the Shelf converts: the catalogue, the backends, the staging ledger (nil: `Convert`
/// beside the shelf's root, Application Support/Overhead/Convert in the app), the shelf the
/// results join (nil: the module's own store) and the folder every result is saved in.
struct ConvertSetup {
    var catalogue = ConvertCatalogue()
    var backends = ConversionBackends()
    var ledger: URL?
    var shelf: (any ShelfLinking)?
    /// Where every conversion, compress, zip and unzip result is saved, whatever its origin
    ///; nil: the folder chosen in Settings, else the module's Downloads
    /// folder.
    var results: URL?
}

/// The Shelf's conversions: the board, the jobs' work off the main actor, and what a job's
/// end does (the result linked on the shelf, a peek). Owned by `ShelfModule`, which sets the
/// hooks to its shell context.
@MainActor
@Observable
final class ConversionCenter {
    nonisolated static let notOnShelf = "Saved; couldn't add to Shelf"
    nonisolated static let failedPeek = "Conversion failed"
    nonisolated static let noSavingsPeek = "No savings"

    /// The finish peek: "Converted to PDF", "Compressed - saved 12 MB".
    nonisolated static func doneText(_ job: ConversionJob) -> String {
        guard let saved = job.savedBytes else { return job.action.doneText }
        return "\(job.action.doneText) - saved \(ByteCountFormatter.string(fromByteCount: saved, countStyle: .file))"
    }
    nonisolated static let peekKey = "shelf.convert"

    private(set) var board = ConversionBoard()

    @ObservationIgnored let catalogue: ConvertCatalogue
    @ObservationIgnored private let runner: ConversionRunner
    /// The folder a job starting now saves its result in, read per job so a change in
    /// Settings applies to the next one.
    @ObservationIgnored var results: () -> URL
    /// One task per running job.
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored var now: () -> TimeInterval = { 0 }
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored var peek: (PeekItem) -> Void = { _ in }
    /// Links a result on the shelf; throws when the shelf could not take it.
    @ObservationIgnored var addToShelf: (URL) throws -> Void = { _ in }

    init(catalogue: ConvertCatalogue, backends: ConversionBackends, ledger: URL, results: @escaping () -> URL) {
        self.catalogue = catalogue
        runner = ConversionRunner(backends: backends, ledger: ledger)
        self.results = results
    }

    /// Removes staging a quit or crash left behind; called once as the module starts.
    func cleanLeftovers() {
        ConversionStaging.cleanLeftovers(ledger: runner.ledger)
    }

    /// Starts `action` on the files (one job per file, or one for the whole ordered selection)
    /// and remembers it as the type's choice. Nothing starts when the action is not offered
    /// for these files.
    @discardableResult
    func convert(_ files: [URL], action: ConvertAction, origin: ConversionOrigin) -> [ConversionJob] {
        guard catalogue.actions(for: files).contains(action) else { return [] }
        catalogue.remember(action, for: files)
        let groups = action.perFile ? files.map { [$0] } : [files]
        let destination = results()
        let jobs = groups.map { board.add($0, action: action, destination: destination, owner: origin) }
        changed()
        for job in jobs where job.isRunning { run(job) }
        return jobs
    }

    func retry(_ id: UUID) {
        guard let job = board.retry(id) else { return }
        changed()
        if job.isRunning { run(job) }
    }

    /// A running job stops: a child process (ffmpeg, ditto, osascript) is terminated, work
    /// already handed to ImageIO or PDFKit finishes first; it ends cancelled. A queued or
    /// ended one just leaves.
    func cancel(_ id: UUID) {
        if let task = tasks[id] {
            task.cancel()
        } else {
            dismiss(id)
        }
    }

    func dismiss(_ id: UUID) {
        board.dismiss(id)
        startQueued()
        changed()
    }

    func expire() {
        let before = board.jobs.count
        board.expire(now: now())
        if board.jobs.count != before { changed() }
    }

    /// Waits for every running job, those started meanwhile included.
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    /// Running conversions together on one shoulder: a ring (a fraction only when every
    /// running job measures one) and a count past one.
    var liveItem: LiveItem? {
        let running = board.running
        guard !running.isEmpty else { return nil }
        let fractions = running.compactMap { job -> Double? in
            if case let .processing(fraction?) = job.phase { fraction } else { nil }
        }
        let progress = fractions.count == running.count ? fractions.reduce(0, +) / Double(fractions.count) : nil
        return LiveItem(
            feature: LiveFeature(kind: .conversion),
            shoulder: ShoulderContent(
                lead: .ring(progress: progress),
                trail: progress.map { .value(ShelfModule.percent($0)) } ?? .symbol(ShelfSymbols.convert),
                tint: Palette.shelf,
                count: running.count > 1 ? running.count : nil
            ),
            notice: ShelfModule.conversionNotice.id
        )
    }

    // MARK: - Running

    private func run(_ job: ConversionJob) {
        guard tasks[job.id] == nil else { return }
        let work = ConversionWork(id: job.id, inputs: job.inputs, action: job.action, destination: job.destination)
        let runner = self.runner
        let id = job.id
        tasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
            let end = await runner.run(work) { [weak self] event in await self?.receive(event, for: id) }
            await self?.finished(id, end)
        }
    }

    private func finished(_ id: UUID, _ end: ConversionEvent) {
        tasks[id] = nil
        receive(end, for: id)
    }

    private func receive(_ event: ConversionEvent, for id: UUID) {
        // An event for no running job (late, or after a cancel) changes nothing.
        guard let job = board.running.first(where: { $0.id == id }) else { return }
        var linked = true
        if case let .done(url) = event {
            do { try addToShelf(url) } catch { linked = false }
        }
        guard board.apply(event, to: id, now: now()) else {
            changed()
            return
        }
        switch event {
        case .done where linked:
            let ended = board.jobs.first { $0.id == id } ?? job
            peek(PeekItem(key: Self.peekKey, text: Self.doneText(ended), symbol: ShelfSymbols.converted, tint: .green,
                          notice: ShelfModule.convertedNotice.id))
        case .done:
            board.setNote(id, Self.notOnShelf)
            // Saved, so it finished: the finish notice, in the problem's colour.
            peek(PeekItem(key: Self.peekKey, text: Self.notOnShelf, symbol: ShelfSymbols.problem, tint: .orange,
                          notice: ShelfModule.convertedNotice.id))
        case let .failed(reason):
            let text = reason == ConversionRunner.noSavings ? Self.noSavingsPeek : Self.failedPeek
            peek(PeekItem(key: Self.peekKey, text: text, symbol: ShelfSymbols.problem, tint: .orange,
                          notice: ShelfModule.conversionFailedNotice.id))
        default:
            break
        }
        startQueued()
        changed()
    }

    private func startQueued() {
        for job in board.promote() { run(job) }
    }
}
