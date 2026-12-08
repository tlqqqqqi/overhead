import AppKit
import SwiftUI

/// One conversion on the Shelf tab, laid out as a download card (DESIGN.md; `cardFrame`,
/// `CardButton`): a ring while it runs, the result's thumbnail once saved (drag it out), the
/// warning symbol on a failure; the file's name; what it is doing; then Show in Finder, or
/// Retry.
struct ConversionCardView: View {
    let module: ShelfModule
    let job: ConversionJob

    /// "PNG to JPG", "Compress JPG".
    static func route(_ action: ConvertAction) -> String { action.route }

    /// "PNG to JPG · Converting", "· 42%", "· Saved"; a failure's reason has its own line.
    static func statusLine(_ job: ConversionJob) -> String {
        let route = route(job.action)
        let state: String? = switch job.phase {
        case .queued: "Queued"
        case let .waiting(reason): reason
        case let .processing(fraction): fraction.map(ShelfModule.percent) ?? "Converting"
        case .validating: "Checking"
        case .publishing: "Saving"
        case .done: job.note ?? "Saved"
        case .failed, .cancelled: nil
        }
        return state.map { "\(route) \u{00B7} \($0)" } ?? route
    }

    var body: some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(job.name)
                Text(Self.statusLine(job))
                    .font(.system(size: 12))
                    .foregroundStyle(job.note == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.warning))
                    .monospacedDigit()
                    .lineLimit(1)
                if let failure = job.failure {
                    Text(failure)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(failure)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .cardFrame()
        .accessibilityElement(children: .contain)
    }

    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: ShelfCardLook.tileRadius, style: .continuous)
                .fill(.fill.quaternary)
            switch job.phase {
            case .queued:
                Image(systemName: ShelfSymbols.convert)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
            case let .processing(fraction):
                ProgressRing(progress: fraction, tint: Palette.shelf, size: 22)
            case .waiting, .validating, .publishing:
                ProgressRing(progress: nil, tint: Palette.shelf, size: 22)
            case let .done(url):
                ShelfThumbnail(url: url, side: 40)
            case .failed, .cancelled:
                Image(systemName: ShelfSymbols.problem)
                    .font(.system(size: 17, weight: .semibold))
                    .symbolRenderingMode(.multicolor)
                    .foregroundStyle(Palette.warning)
            }
        }
        .frame(width: ShelfCardLook.tile.width, height: ShelfCardLook.tile.height)
        .clipShape(RoundedRectangle(cornerRadius: ShelfCardLook.tileRadius, style: .continuous))
        .onDrag { job.result.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
        .help(job.result == nil ? "" : "Drag the file out")
        .accessibilityLabel(job.isRunning ? "Converting" : job.result != nil ? "Converted" : "")
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch job.phase {
            case .done:
                CardButton(symbol: ShelfSymbols.reveal, label: "Show in Finder") { module.revealConversion(job.id) }
                CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissConversion(job.id) }
            case .failed:
                CardButton(symbol: ShelfSymbols.retry, label: "Try again", prominent: true) { module.retryConversion(job.id) }
                CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissConversion(job.id) }
            case .cancelled:
                EmptyView()
            default:
                CardButton(symbol: ShelfSymbols.remove, label: "Cancel the conversion") { module.cancelConversion(job.id) }
            }
        }
    }
}
