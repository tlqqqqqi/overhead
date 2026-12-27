import SwiftUI

/// Files dropped on Convert wait here for an action, after the drag has ended:
/// up to four actions for the type, the type's last choice filled as the one primary
/// button, why other actions are missing, and Cancel. The picker grows out of the Convert tile
/// (`ShelfMorph`), on the content spring.
struct ConvertPicker: View {
    let module: ShelfModule
    let files: [URL]
    /// The Convert tile's morph; nil under Reduce Motion (a cross-fade only).
    var morph: Namespace.ID?

    var body: some View {
        ConvertPickerFace(
            files: files,
            actions: module.pendingConvertActions,
            highlight: module.pendingConvertHighlight,
            notes: module.pendingConvertNotes,
            choose: { module.choosePendingConvert($0) },
            cancel: { module.cancelPendingConvert() },
            toolOffer: module.convertNeedsTools ? ConvertToolOffer(module.tools) : nil,
            fetchTools: { module.downloadConvertTools() },
            folder: module.saveFolder.lastPathComponent
        )
        .shelfMorph(ShelfMorph.convert, in: morph)
    }
}

/// The picker's look, apart from the module, so renders can draw it.
struct ConvertPickerFace: View {
    let files: [URL]
    let actions: [ConvertAction]
    let highlight: ConvertAction?
    let notes: [String]
    let choose: (ConvertAction) -> Void
    let cancel: () -> Void
    /// In place of the ffmpeg note: the offer to fetch it, its progress or why it failed.
    var toolOffer: ConvertToolOffer? = nil
    var fetchTools: () -> Void = {}
    /// Where the result goes: the folder chosen in Settings.
    var folder = "Downloads"

    static func heading(for files: [URL]) -> String {
        files.count == 1 ? "Convert \(files[0].lastPathComponent)" : "Convert \(files.count) files"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let first = files.first {
                    ShelfThumbnail(url: first, side: 26)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(Self.heading(for: files))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Saves to \(folder)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                PickerButton(title: "Cancel", primary: false, action: cancel)
                    .fixedSize()
            }
            HStack(spacing: 8) {
                ForEach(actions) { action in
                    PickerButton(title: action.title, primary: action == highlight) { choose(action) }
                        .accessibilityHint(action == highlight ? "Last used for this type" : "")
                }
            }
            if let toolOffer {
                HStack(spacing: 8) {
                    Label(toolOffer.note, systemImage: ShelfSymbols.note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(toolOffer.note)
                    Spacer(minLength: 8)
                    if let button = toolOffer.button {
                        PickerButton(title: button, primary: false, action: fetchTools)
                            .fixedSize()
                    }
                }
            } else if let note = notes.first {
                Label(note, systemImage: ShelfSymbols.note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(notes.joined(separator: "\n"))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// DESIGN.md Buttons: the primary is a filled capsule, one per view; the rest are
/// `surfaceHover` capsules. All 12 semibold, so "Convert to HEIC" fits a quarter of the row.
private struct PickerButton: View {
    /// Four share the row; fewer stay this wide instead of stretching across it.
    static let maxWidth: CGFloat = 150

    let title: String
    let primary: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(primary ? AnyShapeStyle(Color.black) : AnyShapeStyle(isHovered ? .primary : .secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8)
                .frame(maxWidth: PickerButton.maxWidth, minHeight: 30)
                .background(background, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PickerPress(reduced: reduceMotion))
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
    }

    private var background: AnyShapeStyle {
        if primary { return AnyShapeStyle(Palette.shelf.opacity(isHovered ? 0.85 : 1)) }
        return isHovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary)
    }
}

private struct PickerPress: ButtonStyle {
    let reduced: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.94 : 1)
            .animation(ShelfMotion.content(reduced: reduced), value: configuration.isPressed)
    }
}

/// Views that are one view moving between screens (`matchedGeometryEffect`): the Convert tile
/// growing into the picker.
enum ShelfMorph {
    static let convert = "shelf.convert"
}

extension View {
    /// Links this view's frame to the others with `id` in `namespace`; nothing without one.
    @ViewBuilder
    func shelfMorph(_ id: String, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: id, in: namespace)
        } else {
            self
        }
    }
}

/// The picker's line about ffmpeg when Overhead can fetch it.
struct ConvertToolOffer: Equatable {
    var note: String
    /// nil while it downloads.
    var button: String?

    @MainActor
    init(_ tools: ToolSetup) {
        switch tools.phase {
        case let .downloading(fraction):
            note = "\(tools.progressText) \u{00B7} \(ShelfModule.percent(fraction))"
            button = nil
        case let .failed(message):
            note = message
            button = "Try again"
        default:
            note = "Video and audio need ffmpeg, a free tool"
            // The click is the consent: when a download's offer is pending, it fetches yt-dlp too.
            button = tools.phase == .offered && tools.need == .download ? "Download yt-dlp and ffmpeg" : "Download ffmpeg"
        }
    }
}
