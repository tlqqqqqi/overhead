import SwiftUI

/// A parked zip's contents for its hover peek (`ShelfModule.zipPeek`).
struct ZipPeek: Equatable, Sendable {
    /// Paths inside the zip, in archive order.
    var names: [String]
    /// Files past the list.
    var more: Int

    var total: Int { names.count + more }

    /// One pass over a zip's entries keeping only the first `limit` file names and the count:
    /// a folder's own entry and macOS clutter (`__MACOSX`, `.DS_Store`) left out. nil once the
    /// current task is cancelled (checked every 4096 entries).
    nonisolated static func summary(of entries: [ZipEntry], limit: Int) -> ZipPeek? {
        var names: [String] = []
        var count = 0
        for (index, entry) in entries.enumerated() {
            if index % 4096 == 0, Task.isCancelled { return nil }
            let name = entry.name
            guard !name.hasSuffix("/"), !name.hasPrefix("__MACOSX/"), !name.hasSuffix("/.DS_Store"), name != ".DS_Store"
            else { continue }
            count += 1
            if names.count < limit { names.append(name) }
        }
        return ZipPeek(names: names, more: count - names.count)
    }
}

/// A zip's hover peek: its name and file count, the first few paths, and how many more.
/// Laid over the files area beside the tile; it takes no clicks, so the hover stays on the tile.
struct ZipPeekCard: View {
    static let delay: Duration = .milliseconds(350)
    static let width: CGFloat = 220
    /// One line of 11 pt text: title, four paths and the rest fit the tab's 104 pt files area.
    static let row: CGFloat = 13

    let name: String
    let peek: ZipPeek

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(peek.total == 1 ? "1 file" : "\(peek.total) files")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(height: Self.row)
            .padding(.bottom, 3)
            ForEach(peek.names, id: \.self) { path in
                Text(path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(height: Self.row)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            if peek.more > 0 {
                Text("and \(peek.more) more")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(height: Self.row)
            }
            if peek.total == 0 {
                Text("Empty")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(width: Self.width, alignment: .leading)
        // Opaque, so the tiles under it do not show through; the group fill on top.
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.tertiary))
        }
        .accessibilityElement(children: .combine)
    }
}
