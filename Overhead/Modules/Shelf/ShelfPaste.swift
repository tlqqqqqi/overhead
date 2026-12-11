import AppKit
import UniformTypeIdentifiers

/// Something pasted or dropped that is not a file yet: it becomes one on the Shelf or in
/// the Pocket.
enum ShelfClip: Equatable, Sendable {
    /// Plain text; rich text arrives here already flattened.
    case text(String)
    /// PNG bytes.
    case image(Data)

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }
}

/// What a paste (or a drop) brings, in this order: file URLs as today, a
/// clipboard holding only a web link as today (the download card), then an image, then text.
enum PastedContent: Equatable {
    case files([URL])
    case link(URL)
    case clip(ShelfClip)
    case nothing
}

/// One dragged item as a drop destination receives it, in order of preference: a URL (files
/// and web links keep today's path), then an image, then plain text, then rich text.
enum ShelfDrop: Equatable, Sendable {
    case url(URL)
    /// Any image format; made a PNG when it is saved.
    case image(Data)
    case text(String)
    case rtf(Data)
    case html(Data)

    /// The drags a drop zone takes; the drag watcher opens the notch for the same ones.
    static let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL] + imageTypes + [.string, .rtf, .html]

    /// PNG and TIFF first, as most apps offer them; then a picture dragged only in its own format.
    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
        + [UTType.jpeg, .heic, .heif, .gif, .webP, .bmp, .image].map { NSPasteboard.PasteboardType($0.identifier) }

    /// What a drag pasteboard carries: every URL when it has any (a picture file stays a file),
    /// else its picture, else its text.
    @MainActor
    static func read(_ pasteboard: NSPasteboard) -> [ShelfDrop] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        if !urls.isEmpty { return urls.map(ShelfDrop.url) }
        for type in imageTypes {
            if let data = pasteboard.data(forType: type) { return [.image(data)] }
        }
        if let text = pasteboard.string(forType: .string) { return [.text(text)] }
        if let rtf = pasteboard.data(forType: .rtf) { return [.rtf(rtf)] }
        if let html = pasteboard.data(forType: .html) { return [.html(html)] }
        return []
    }

    /// What the drag is, without loading a picture or text; nil when it brings nothing usable.
    @MainActor
    static func kind(of pasteboard: NSPasteboard) -> ShelfDropKind? {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return .files }
        return pasteboard.availableType(from: pasteboardTypes) == nil ? nil : .other
    }
}

/// Reading, naming and writing pasted content. Pure apart from AppKit's text and image
/// decoding, which runs on the main actor (HTML import needs it).
@MainActor
enum ShelfPaste {
    /// A text file's name is at most this many characters before ".txt".
    nonisolated static let nameLimit = 40

    // MARK: - Reading

    /// What `pasteboard` holds, by the precedence above. Reading the general pasteboard on a
    /// Cmd-V is a user-originated paste, which macOS allows without its alert.
    static func read(_ pasteboard: NSPasteboard) -> PastedContent {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return .files(files.map(\.standardizedFileURL)) }
        let types = pasteboard.types ?? []
        let text = pasteboard.string(forType: .string)
        // Only a web link: today's link path. A link beside an image is not "only a link".
        let hasImage = types.contains(.png) || types.contains(.tiff)
        if !hasImage, let text, let link = VideoLink.parse(text) { return .link(link) }
        if !hasImage, text == nil, let url = pasteboard.string(forType: .URL).flatMap(VideoLink.parse) { return .link(url) }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), let png = png(from: data) { return .clip(.image(png)) }
        }
        if let text { return textClip(text) }
        if let rtf = pasteboard.data(forType: .rtf), let flat = plainText(rtf: rtf) { return textClip(flat) }
        if let html = pasteboard.data(forType: .html), let flat = plainText(html: html) { return textClip(flat) }
        return .nothing
    }

    /// What a drop carries, by the same precedence.
    static func content(of drops: [ShelfDrop]) -> PastedContent {
        var urls: [URL] = []
        var image: Data?
        var text: String?
        var rich: String?
        for drop in drops {
            switch drop {
            case .url(let url): urls.append(url)
            case .image(let data): image = image ?? data
            case .text(let string): text = text ?? string
            case .rtf(let data): rich = rich ?? plainText(rtf: data)
            case .html(let data): rich = rich ?? plainText(html: data)
            }
        }
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { return .files(files) }
        if let link = urls.first(where: VideoLink.isWebLink) { return .link(link) }
        if let image, let png = png(from: image) { return .clip(.image(png)) }
        if let text = text ?? rich { return textClip(text) }
        return .nothing
    }

    private static func textClip(_ text: String) -> PastedContent {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .nothing : .clip(.text(text))
    }

    /// Image data of any format AppKit reads, as PNG; nil when it is not an image.
    static func png(from data: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: data) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    static func plainText(rtf data: Data) -> String? {
        try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                documentAttributes: nil).string
    }

    static func plainText(html data: Data) -> String? {
        try? NSAttributedString(
            data: data,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue,
            ],
            documentAttributes: nil
        ).string
    }

    // MARK: - Naming

    /// The text's first line, cleaned: characters a file name cannot hold (`/`, `:`, controls)
    /// become spaces, runs of spaces one, leading dots go (no hidden files), cut at a word
    /// boundary to `nameLimit`. "Pasted text <time>.txt" when nothing usable is left.
    nonisolated static func textName(_ text: String, at date: Date) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let illegal = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let spaced = String(String.UnicodeScalarView(line.unicodeScalars.map { illegal.contains($0) ? " " : $0 }))
        var words = spaced.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, first.hasPrefix(".") {
            let trimmed = String(first.drop { $0 == "." })
            if trimmed.isEmpty { words.removeFirst() } else { words[0] = trimmed }
        }
        var base = ""
        for word in words {
            let next = base.isEmpty ? word : base + " " + word
            if next.count > nameLimit {
                if base.isEmpty { base = String(word.prefix(nameLimit)) }
                break
            }
            base = next
        }
        if base.isEmpty { base = "Pasted text \(time(date))" }
        return base + ".txt"
    }

    nonisolated static func imageName(at date: Date) -> String { "Pasted image \(time(date)).png" }

    nonisolated static func name(for clip: ShelfClip, at date: Date) -> String {
        switch clip {
        case .text(let text): textName(text, at: date)
        case .image: imageName(at: date)
        }
    }

    /// The bytes written: UTF-8 text, or the PNG as it is.
    nonisolated static func data(for clip: ShelfClip) -> Data {
        switch clip {
        case .text(let text): Data(text.utf8)
        case .image(let png): png
        }
    }

    /// "14.03.27": colons cannot be in a Finder name.
    private nonisolated static func time(_ date: Date) -> String {
        let format = DateFormatter()
        format.dateFormat = "HH.mm.ss"
        return format.string(from: date)
    }
}

// MARK: - Cmd-V

/// Cmd-V and nothing else, on any keyboard layout (the V key's code is the same in Russian).
enum ShelfPasteKey {
    static let vKeyCode: UInt16 = 9

    static func isPaste(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers == .command else { return false }
        return event.keyCode == vKeyCode || event.charactersIgnoringModifiers?.lowercased() == "v"
    }
}

/// Hears Cmd-V while the notch panel holds the keyboard for the Shelf. A local monitor (only
/// events this app dispatches, so only while one of its windows is key) in the app; a fake in
/// tests.
@MainActor
protocol PasteKeyMonitoring: AnyObject {
    /// Starts listening; Cmd-V calls `onPaste` and goes no further.
    func start(_ onPaste: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor
final class LocalPasteKeyMonitor: PasteKeyMonitoring {
    private var monitor: Any?

    func start(_ onPaste: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard ShelfPasteKey.isPaste(event) else { return event }
            MainActor.assumeIsolated { onPaste() }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
