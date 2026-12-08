import Foundation

/// What one job needs to run, apart from the board.
struct ConversionWork: Sendable {
    var id: UUID
    var inputs: [URL]
    var action: ConvertAction
    var destination: URL
}

/// What a backend left in staging: the file or folder to publish, and the name it is
/// published under (`base`, then `(suffix)` when there is one, then `.ext`).
struct ConversionOutput: Sendable {
    var url: URL
    var base: String
    var suffix: String
    var ext: String
}

/// Runs one job off the main actor: a staging folder on the destination's volume, the
/// backend writes into it, the output is checked (not empty, the expected type; a Compress
/// result must be smaller than its original), then published under a free name. Whatever
/// happens, staging is removed and the originals are only read. Reports each step; returns
/// the terminal event.
struct ConversionRunner: Sendable {
    static let invalidOutput = "The converted file was not valid"
    static let noSavings = "No savings: the original is already as small"

    var backends: ConversionBackends
    /// Where staging folders are recorded for the launch cleanup.
    var ledger: URL

    func run(_ work: ConversionWork, report: @escaping @Sendable (ConversionEvent) async -> Void) async -> ConversionEvent {
        guard let input = work.inputs.first else { return .failed("Nothing to convert") }
        let staging: URL
        do {
            staging = try ConversionStaging.make(for: work.id, in: work.destination, ledger: ledger)
        } catch {
            return .failed(Self.reason(error))
        }
        defer { ConversionStaging.discard(staging, id: work.id, ledger: ledger) }

        await report(.processing(nil))
        let base = switch work.action.role {
        case .zip: work.inputs.count > 1 ? "Archive" : input.lastPathComponent
        default: input.deletingPathExtension().lastPathComponent
        }
        let planned = ConversionOutput(
            url: work.action.outputExtension.isEmpty
                ? staging.appendingPathComponent(base, isDirectory: true)
                : staging.appendingPathComponent(base).appendingPathExtension(work.action.outputExtension),
            base: base, suffix: work.action.nameSuffix, ext: work.action.outputExtension
        )
        let output: ConversionOutput
        do {
            output = try await perform(work, planned: planned, staging: staging, report: report)
        } catch {
            return Task.isCancelled ? .cancelled : .failed(Self.reason(error))
        }
        if Task.isCancelled { return .cancelled }

        await report(.validating)
        guard Self.isNonEmpty(output.url), await isValid(output.url, for: work.action) else { return .failed(Self.invalidOutput) }
        if work.action.role == .compress {
            let before = work.inputs.reduce(Int64(0)) { $0 + Self.size(of: $1) }
            let after = Self.size(of: output.url)
            guard after < before else { return .failed(Self.noSavings) }
            await report(.saved(before - after))
        }
        if Task.isCancelled { return .cancelled }

        await report(.publishing)
        do {
            let url = try ConversionPublisher.publish(
                output.url, into: work.destination, base: output.base, suffix: output.suffix, ext: output.ext
            )
            return .done(url)
        } catch {
            return .failed("Couldn't save to \(work.destination.lastPathComponent)")
        }
    }

    /// Hands the work to its backend; returns what to publish.
    private func perform(
        _ work: ConversionWork, planned: ConversionOutput, staging: URL,
        report: @escaping @Sendable (ConversionEvent) async -> Void
    ) async throws -> ConversionOutput {
        let input = work.inputs[0]
        switch work.action.operation {
        case let .image(format):
            try await backends.image.convert(input, to: planned.url, format: format)
        case let .compressImage(format):
            try await backends.image.compress(input, to: planned.url, format: format)
        case .mergePDFs:
            try await backends.pdf.merge(work.inputs, to: planned.url)
        case .imagesToPDF:
            try await backends.pdf.makePDF(from: work.inputs, to: planned.url)
        case .pdfToImages:
            try await backends.pdf.renderPages(of: input, into: planned.url)
        case .compressPDF:
            try await backends.pdf.compress(input, to: planned.url)
        case let .media(target):
            try await backends.media.convert(input, to: planned.url, target: target) { await report(.processing($0)) }
        case .zip:
            try await backends.archive.zip(work.inputs, to: planned.url)
        case let .officePDF(app):
            try await backends.office.export(input, app: app, to: planned.url) { await report(.waiting($0)) }
            await report(.processing(nil))
        case .unzip:
            let free = (try? staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            let item = try await backends.archive.unzip(input, into: staging, limits: .standard(freeBytes: free))
            let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            return ConversionOutput(
                url: item,
                base: isFolder ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent,
                suffix: "", ext: isFolder ? "" : item.pathExtension
            )
        }
        return planned
    }

    private func isValid(_ output: URL, for action: ConvertAction) async -> Bool {
        switch action.operation {
        case let .image(format), let .compressImage(format): backends.image.isValid(output, format: format)
        case .mergePDFs, .imagesToPDF, .compressPDF, .officePDF: backends.pdf.isValid(output)
        case .pdfToImages: backends.pdf.isValidFolder(output)
        case let .media(target): await backends.media.isValid(output, target: target)
        case .zip: await backends.archive.isValidZip(output)
        // Checked item by item while extracting.
        case .unzip: true
        }
    }

    /// A file with bytes, or a folder with at least one item.
    private static func isNonEmpty(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isSymbolicLink != true else { return false }
        if values?.isDirectory == true {
            return !((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).isEmpty
        }
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    /// Bytes in a file, or in every file of a folder.
    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isDirectoryKey]
        let values = try? url.resourceValues(forKeys: keys)
        guard values?.isDirectory == true else { return Int64(values?.fileSize ?? 0) }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let item = walker?.nextObject() as? URL {
            if let file = try? item.resourceValues(forKeys: keys), file.isRegularFile == true {
                total += Int64(file.fileSize ?? 0)
            }
        }
        return total
    }

    private static func reason(_ error: Error) -> String {
        (error as? ConversionError)?.reason ?? error.localizedDescription
    }
}
