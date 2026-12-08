import SwiftUI

/// "Downloads need two free tools...": the offer, its progress or why it failed, on one card
/// row in the download hue like the link card. Download is the one prominent action.
struct ToolOfferCard: View {
    let tools: ToolSetup

    var body: some View {
        HStack(spacing: 12) {
            symbol
                .frame(width: 40, height: 40)
                .background(Palette.fill(Palette.download), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                lines
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons
        }
        .cardFrame()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var symbol: some View {
        if case .failed = tools.phase {
            Image(systemName: ShelfSymbols.problem)
                .font(.system(size: 17, weight: .semibold))
                .symbolRenderingMode(.multicolor)
                .foregroundStyle(Palette.warning)
        } else {
            Image(systemName: ShelfSymbols.startDownload)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.download)
        }
    }

    @ViewBuilder private var lines: some View {
        switch tools.phase {
        case let .downloading(fraction):
            Text("\(tools.progressText) \u{00B7} \(ShelfModule.percent(fraction))")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            CardProgressBar(progress: fraction)
        case let .failed(message):
            Text(message)
                .font(.system(size: 12))
                .lineLimit(2)
                .help(message)
        default:
            Text(tools.offerText)
                .font(.system(size: 12))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch tools.phase {
        case .offered:
            CardButton(symbol: ShelfSymbols.startDownload, label: "Download", prominent: true) { tools.accept() }
            CardButton(symbol: ShelfSymbols.remove, label: "Not now") { tools.decline() }
        case .failed:
            CardButton(symbol: ShelfSymbols.retry, label: "Try again", prominent: true) { tools.accept() }
            CardButton(symbol: ShelfSymbols.remove, label: "Not now") { tools.decline() }
        default:
            EmptyView()
        }
    }
}
