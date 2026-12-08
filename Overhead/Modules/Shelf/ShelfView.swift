import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Every SF Symbol the shelf shows; a test checks each exists.
enum ShelfSymbols {
    static let tab = "tray"
    static let dropShelf = "tray.and.arrow.down"
    static let airDrop = "dot.radiowaves.up.forward"
    static let preview = "eye"
    static let remove = "xmark"
    static let clear = "trash"
    static let problem = "exclamationmark.triangle.fill"
    static let dismiss = "xmark.circle.fill"
    static let pasteLink = "link.badge.plus"
    static let download = "arrow.down.circle"
    static let downloaded = "checkmark.circle.fill"
    static let cancel = "stop.circle"
    static let video = "play.rectangle.fill"
    static let startDownload = "arrow.down"
    static let retry = "arrow.clockwise"
    static let info = "info"
    static let reveal = "magnifyingglass"
    static let history = "clock.arrow.circlepath"
    static let copy = "doc.on.doc"
    static let cancelled = "xmark.circle"
    static let playlist = "rectangle.stack.fill"
    static let queued = "rectangle.stack"
    static let paused = "pause.circle.fill"
    static let convert = "arrow.triangle.2.circlepath"
    static let converted = "checkmark.circle.fill"
    static let note = "info.circle"

    static let all = [
        tab, dropShelf, airDrop, preview, remove, clear, problem, dismiss, pasteLink, download, downloaded, cancel,
        video, startDownload, retry, info, reveal, history, copy, cancelled, playlist, queued, paused, convert, converted, note,
    ]
}

/// The Shelf tab (520 x 160, DESIGN.md): a header with the size line and actions over a row of
/// file tiles, then the "video link detected" card, one card per conversion and one per
/// download, each adding a row to the tab. A failure's full text opens in place of the tiles; Recent downloads is its
/// own screen in place of the whole tab. While a
/// file drag is under way, the drop tiles instead; files dropped on Convert, its picker
/// (`ConvertPicker`).
struct ShelfView: View {
    let module: ShelfModule

    /// AirDrop keeps its own blue, apart from the shelf's cyan.
    static let airDropHue = Color.blue

    @State private var page: Page = .files
    /// The zip tile under the pointer, and what it holds once read.
    @State private var peekItem: UUID?
    @State private var peek: ZipPeek?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Page: Equatable {
        case files
        case detail(UUID)
    }

    /// The Convert tile and the picker it grows into.
    @Namespace private var morph

    /// The screens change on the content spring: the tiles fade, the Convert tile grows into the
    /// picker (opacity and scale on the way, DESIGN.md Motion); Reduce Motion cross-fades.
    var body: some View {
        ZStack {
            switch module.screen {
            case .dropTiles:
                DropTargets(module: module, morph: reduceMotion ? nil : morph)
                    .transition(.opacity)
            case .convertPicker:
                ConvertPicker(module: module, files: module.pendingConvert ?? [], morph: reduceMotion ? nil : morph)
                    .transition(ShelfMotion.reveal(reduced: reduceMotion))
            case .history:
                RecentDownloadsScreen(records: module.history) { module.closeHistory() }
                    .transition(.identity)
            case .files:
                files.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(ShelfMotion.content(reduced: reduceMotion), value: module.screen)
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 8) {
            ShelfHeader(module: module) { module.openHistory() }
            pageContent
                .frame(maxHeight: .infinity)
            if page == .files {
                cards
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .dropDestination(for: ShelfDrop.self) { drops, _ in
            module.dropOnShelf(drops)
        }
        // The pointer on the Shelf takes the keyboard for Cmd-V.
        .onHover { module.pointerOnShelf($0) }
        .onDisappear { module.pointerOnShelf(false) }
        .animation(ShelfMotion.content(reduced: reduceMotion), value: module.downloads.cards.map(\.id))
        .animation(ShelfMotion.content(reduced: reduceMotion), value: module.linkOffer)
        .animation(ShelfMotion.content(reduced: reduceMotion), value: module.tools.isShown)
        .animation(ShelfMotion.content(reduced: reduceMotion), value: module.conversions.board.jobs.map(\.id))
        .overlay(alignment: peekAlignment) {
            if let peek, let item = module.items.first(where: { $0.id == peekItem }) {
                ZipPeekCard(name: item.name, peek: peek)
                    .allowsHitTesting(false)
                    .transition(ShelfMotion.reveal(reduced: reduceMotion))
            }
        }
        .animation(ShelfMotion.content(reduced: reduceMotion), value: peek)
        .task(id: peekItem) {
            peek = nil
            guard let id = peekItem, let item = module.items.first(where: { $0.id == id }) else { return }
            // A pointer passing over the tile does not open it.
            try? await Task.sleep(for: ZipPeekCard.delay)
            guard !Task.isCancelled else { return }
            let read = await module.zipPeek(item)
            guard !Task.isCancelled, peekItem == id else { return }
            peek = read
        }
    }

    /// The peek sits on the side away from its tile, so the tile stays in view.
    private var peekAlignment: Alignment {
        guard let index = module.items.firstIndex(where: { $0.id == peekItem }) else { return .topTrailing }
        let centre = (CGFloat(index) + 0.5) * ShelfTile.slot
        return centre > (ShelfModule.sectionSize.width - 32) / 2 ? .topLeading : .topTrailing
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .files:
            // The last file leaving (or Clear) fades into the empty state, not a cut.
            ZStack {
                if module.items.isEmpty {
                    EmptyShelf().transition(.opacity)
                } else {
                    TileRow(module: module) { item, hovering in
                        if hovering, item.name.lowercased().hasSuffix(".zip") {
                            peekItem = item.id
                        } else if !hovering, peekItem == item.id {
                            peekItem = nil
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(ShelfMotion.removal(reduced: reduceMotion), value: module.items.isEmpty)
        case let .detail(id):
            if let card = module.downloads.cards.first(where: { $0.id == id }) {
                DownloadDetailView(card: card) { page = .files }
            } else {
                EmptyShelf()
            }
        }
    }

    /// Past the shell's largest open size the card list scrolls.
    @ViewBuilder private var cards: some View {
        if module.cardsHeight > ShelfModule.cardsMaxHeight {
            ScrollView(.vertical) { cardStack }
                .scrollIndicators(.automatic)
                .frame(height: ShelfModule.cardsMaxHeight - 8)
        } else {
            cardStack
        }
    }

    private var cardStack: some View {
        CardList(module: module) { page = .detail($0.id) }
    }
}

/// The tools offer, the link card, each conversion, then each download card, with a playlist's queued videos
/// as one row.
struct CardList: View {
    let module: ShelfModule
    var showDetail: (DownloadCard) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            if module.tools.isShown {
                ToolOfferCard(tools: module.tools)
                    .transition(ShelfMotion.tile(reduced: reduceMotion))
            }
            if let offer = module.linkOffer {
                LinkOfferCard(module: module, offer: offer)
                    .transition(ShelfMotion.tile(reduced: reduceMotion))
            }
            ForEach(module.conversions.board.jobs) { job in
                ConversionCardView(module: module, job: job)
                    .transition(ShelfMotion.tile(reduced: reduceMotion))
            }
            ForEach(module.cardRows) { row in
                switch row {
                case let .card(card):
                    DownloadCardView(module: module, card: card, showDetail: showDetail)
                        .transition(ShelfMotion.tile(reduced: reduceMotion))
                case let .queued(group):
                    QueuedGroupRow(group: group)
                        .transition(ShelfMotion.tile(reduced: reduceMotion))
                }
            }
        }
    }
}

struct ShelfHeader: View {
    let module: ShelfModule
    let openHistory: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if let problem = module.problem {
                Image(systemName: ShelfSymbols.problem)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(problem)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(problem)
                ShelfIconButton(symbol: ShelfSymbols.dismiss, label: "Dismiss") { module.problem = nil }
            } else {
                Text(module.selection.isEmpty
                    ? ShelfModule.sizeLine(count: module.items.count, bytes: module.totalSize)
                    : "\(module.selection.count) selected")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 8)
            SelectionActions(module: module)
            ShelfIconButton(symbol: ShelfSymbols.pasteLink, label: "Download a video from the copied link") {
                module.pasteLink()
            }
            ShelfIconButton(symbol: ShelfSymbols.history, label: "Recent downloads") { openHistory() }
            ShelfIconButton(symbol: ShelfSymbols.airDrop, label: "AirDrop") { module.airDrop() }
                .disabled(module.items.isEmpty)
            ShelfIconButton(symbol: ShelfSymbols.clear, label: "Clear the shelf") { module.clearAll() }
                .disabled(module.items.isEmpty)
        }
        .frame(height: 24)
    }
}

/// Compress, Zip and Unzip for the selected files: secondary capsules, shown only while
/// something is selected and only those the selection offers.
private struct SelectionActions: View {
    let module: ShelfModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Read once per render: each read scans the catalogue for the selected files.
        let actions = module.selectionActions
        HStack(spacing: 4) {
            ForEach(actions) { action in
                SelectionActionButton(title: action.selectionTitle) { module.runOnSelection(action) }
                    .transition(ShelfMotion.tile(reduced: reduceMotion))
            }
        }
        .padding(.trailing, actions.isEmpty ? 0 : 4)
        .animation(ShelfMotion.content(reduced: reduceMotion), value: actions)
    }
}

extension ConvertAction {
    /// The shelf's selection button: "Compress", "Zip", "Unzip".
    var selectionTitle: String {
        switch role {
        case .compress: "Compress"
        case .zip: "Zip"
        case .unzip: "Unzip"
        case .convert: title
        }
    }
}

/// DESIGN.md Buttons, secondary: a `surfaceHover` capsule.
private struct SelectionActionButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(isHovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(title) the selected files")
        .help("\(title) the selected files")
    }
}

private struct EmptyShelf: View {
    var body: some View {
        Text("Drop files or a video link here; files stay for a day")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shelf motion (DESIGN.md, Motion): content springs never bounce; Reduce Motion turns every
/// change into a short cross-fade.
enum ShelfMotion {
    static func content(reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 1)
    }

    /// A screen growing in (the Convert picker): opacity and a slight scale (DESIGN.md Motion,
    /// Open); Reduce Motion: opacity only.
    static func reveal(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96))
    }

    static func tile(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .scale(scale: 0.8).combined(with: .opacity)
    }

    /// A parked file leaving (its x, expiry, Clear): it fades and shrinks a little while the
    /// rest slide into place on the same spring ("the rest jump").
    static func removal(reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.85)
    }

    static func fileTile(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .scale(scale: 0.8).combined(with: .opacity),
            removal: .opacity.combined(with: .scale(scale: 0.9))
        )
    }
}

private struct TileRow: View {
    let module: ShelfModule
    /// The pointer entering or leaving a tile.
    var hover: (ShelfItem, Bool) -> Void = { _, _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(module.items) { item in
                    ShelfTile(module: module, item: item) { hover(item, $0) }
                        .transition(ShelfMotion.fileTile(reduced: reduceMotion))
                }
            }
            .animation(ShelfMotion.removal(reduced: reduceMotion), value: module.items.map(\.id))
        }
        .scrollIndicators(.never)
    }
}

/// One parked file: thumbnail and name. Click selects, double click previews, drag takes a
/// copy out (the shelf keeps its own); hover reveals preview and remove.
private struct ShelfTile: View {
    /// A tile's width with its padding, plus the row's spacing.
    static let slot: CGFloat = 72 + 8 + 4

    let module: ShelfModule
    let item: ShelfItem
    var hoverChanged: (Bool) -> Void = { _ in }
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var url: URL { module.fileURL(of: item) }
    private var isSelected: Bool { module.selection.contains(item.id) }

    var body: some View {
        VStack(spacing: 4) {
            ShelfThumbnail(url: url)
            Text(item.name)
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: 72)
        .padding(4)
        .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(ShelfMotion.content(reduced: reduceMotion), value: isSelected)
        .overlay(alignment: .topLeading) {
            if isHovered {
                TileButton(symbol: ShelfSymbols.preview, label: "Preview") { module.preview(item) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isHovered {
                TileButton(symbol: ShelfSymbols.remove, label: "Remove from the shelf") { module.remove(item.id) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { module.preview(item) }
        .onTapGesture { module.select(item.id) }
        .onHover { isHovered = $0; hoverChanged($0) }
        .onDrag {
            NSItemProvider(contentsOf: url) ?? NSItemProvider()
        } preview: {
            ShelfThumbnail(url: url)
        }
        .help(item.name)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var background: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(Palette.fill(Palette.shelf)) }
        if isHovered { return AnyShapeStyle(.fill.quaternary) }
        return AnyShapeStyle(.clear)
    }
}

/// A small round control on a tile's corner.
/// The Shelf's small round badge (remove, preview); the Pocket shares it.
struct TileButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 18, height: 18)
                .background(Color.black.opacity(0.7), in: Circle())
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A file's Quick Look thumbnail, the Finder icon until it arrives.
struct ShelfThumbnail: View {
    let url: URL
    var side: CGFloat = 48
    @State private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .task(id: url) {
                thumbnail = await ShelfThumbnail.make(url, side: side)?.image
            }
    }

    /// Wraps the image so it can cross from the generator's queue to the view.
    struct Box: @unchecked Sendable { let image: NSImage }

    nonisolated static func make(_ url: URL, side: CGFloat) async -> Box? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: side, height: side), scale: 2, representationTypes: .all
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation.map { Box(image: $0.nsImage) })
            }
        }
    }
}

/// Where a drag can land (drop zones, NotchNook's three tiles): Files Tray, AirDrop
/// and, when the payload converts, Convert. Each tile's own drop destination hands the payload
/// to the module, which takes it once.
struct DropTargets: View {
    let module: ShelfModule
    /// The Convert tile's morph into the picker; nil under Reduce Motion.
    var morph: Namespace.ID?

    var body: some View {
        HStack(spacing: 12) {
            ForEach(module.dropTiles) { tile in
                Group {
                    // Files Tray also takes dragged text and pictures; AirDrop and
                    // Convert take files only, so they do not light up for text.
                    if tile == .filesTray {
                        DropTarget<ShelfDrop>(symbol: tile.symbol, title: tile.title, hue: tile.hue) { drops in
                            module.drop(drops, on: tile)
                        }
                    } else {
                        DropTarget<URL>(symbol: tile.symbol, title: tile.title, hue: tile.hue) { urls in
                            module.drop(urls, on: tile)
                        }
                    }
                }
                .shelfMorph(ShelfMorph.convert, in: tile == .convert ? morph : nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ShelfModule.DropTile {
    var title: String {
        switch self {
        case .filesTray: "Files Tray"
        case .airDrop: "AirDrop"
        case .convert: "Convert"
        }
    }

    var symbol: String {
        switch self {
        case .filesTray: ShelfSymbols.dropShelf
        case .airDrop: ShelfSymbols.airDrop
        case .convert: ShelfSymbols.convert
        }
    }

    var hue: Color {
        switch self {
        case .filesTray, .convert: Palette.shelf
        case .airDrop: ShelfView.airDropHue
        }
    }
}

private struct DropTarget<Payload: Transferable>: View {
    let symbol: String
    let title: String
    let hue: Color
    /// False when the module refuses the drop (another destination took it, nothing usable).
    let onDrop: ([Payload]) -> Bool
    @State private var isTargeted = false

    var body: some View {
        DropTileFace(symbol: symbol, title: title, hue: hue, isTargeted: isTargeted)
            .dropDestination(for: Payload.self) { urls, _ in
                onDrop(urls)
            } isTargeted: {
                isTargeted = $0
            }
            .accessibilityLabel("Drop on \(title)")
    }
}

/// A drop tile's look, apart from its drop destination (which ImageRenderer cannot draw).
struct DropTileFace: View {
    let symbol: String
    let title: String
    let hue: Color
    var isTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hue)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isTargeted ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            isTargeted ? AnyShapeStyle(Palette.fill(hue)) : AnyShapeStyle(.fill.quinary),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .scaleEffect(isTargeted && !reduceMotion ? 1.02 : 1)
        .animation(ShelfMotion.content(reduced: reduceMotion), value: isTargeted)
    }
}

/// An icon button (DESIGN.md): 30 pt round hit area, hover fill, a soft press. Was 24 pt,
/// which the user found hard to hit and stiff.
struct ShelfIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .symbolRenderingMode(.hierarchical)
        }
        .buttonStyle(ShelfIconButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct ShelfIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledIcon(configuration: configuration)
    }

    private struct StyledIcon: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? (isHovered ? .primary : .secondary) : .tertiary)
                .frame(width: 30, height: 30)
                .background(isHovered && isEnabled ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: Circle())
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }
    }
}

/// The Home glance (offered for the Home editor): how much is parked, or the copied video
/// link with its download button; drops land here too.
struct ShelfWidget: View {
    let module: ShelfModule

    var body: some View {
        VStack(spacing: 4) {
            if let offer = module.linkOffer {
                Image(systemName: ShelfSymbols.video)
                    .font(.system(size: 20, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Palette.download)
                Text(offer.host ?? "Video link")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    CardButton(symbol: ShelfSymbols.startDownload, label: "Download the video", prominent: true) {
                        module.downloadOffer()
                    }
                    CardButton(symbol: ShelfSymbols.remove, label: "Dismiss") { module.dismissOffer() }
                }
            } else {
                Image(systemName: ShelfSymbols.tab)
                    .font(.system(size: 20, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Palette.shelf)
                Text(module.items.isEmpty ? "Shelf" : "\(module.items.count) \(module.items.count == 1 ? "file" : "files")")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                Text(module.items.isEmpty ? "Drop files here" : ByteCountFormatter.string(fromByteCount: module.totalSize, countStyle: .file))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: ShelfDrop.self) { drops, _ in
            module.dropOnShelf(drops)
        }
    }
}
