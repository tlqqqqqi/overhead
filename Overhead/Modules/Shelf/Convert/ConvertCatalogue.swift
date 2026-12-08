import Foundation
import UniformTypeIdentifiers

/// What does the work of a conversion.
enum ConvertBackend: Hashable, Sendable {
    case imageIO
    /// Available when the app is installed.
    case office(OfficeApp)
    case pdfKit
    case ffmpeg
    case archiver

    /// What the picker says when this backend's actions are hidden for being unavailable.
    var missingNote: String? {
        switch self {
        case .ffmpeg: "Install ffmpeg to convert video and audio: brew install ffmpeg"
        default: nil
        }
    }
}

/// An image file format ImageIO writes.
enum ImageFormat: String, Sendable {
    case jpeg
    case png
    case heic

    var type: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        }
    }

    /// As names show it: "JPG", "PNG", "HEIC".
    var title: String {
        switch self {
        case .jpeg: "JPG"
        case .png: "PNG"
        case .heic: "HEIC"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        }
    }
}

/// One thing Convert can do to a selection: its inputs, its backend, how the result is named
/// ("name (JPG).jpg") and what the finish peek says.
struct ConvertAction: Hashable, Identifiable, Sendable {
    /// What the backend does.
    enum Operation: Hashable, Sendable {
        /// Re-encodes an image into another format.
        case image(ImageFormat)
        /// The smallest file of the same format within its quality floor.
        case compressImage(ImageFormat)
        /// Every page of every PDF, in selection order.
        case mergePDFs
        /// One page per image, in selection order.
        case imagesToPDF
        /// One PNG per page, in a folder.
        case pdfToImages
        /// Images downsampled to 150 dpi, text kept.
        case compressPDF
        case media(MediaTarget)
        /// Every input in one .zip.
        case zip
        /// A .zip extracted safely into one folder (or its single item).
        case unzip
        /// Exported by the document's own app.
        case officePDF(OfficeApp)
    }

    /// Where the action belongs: the Convert picker lists every role; the shelf's Compress,
    /// Zip and Unzip commands find their action by role.
    enum Role: Hashable, Sendable {
        case convert
        /// Smaller file of the same kind; a result that is not smaller is discarded.
        case compress
        case zip
        case unzip
    }

    /// Stable: it is what the remembered choice stores.
    let id: String
    /// The picker's label.
    let title: String
    /// The input format as the card names it: "PNG" in "PNG to JPG".
    let inputTitle: String
    /// A file is accepted when its type conforms to one of these.
    let inputTypes: [UTType]
    let backend: ConvertBackend
    let operation: Operation
    /// In brackets after the original's name: "JPG", "compressed".
    let nameSuffix: String
    let outputExtension: String
    /// The finish peek: "Converted to JPG".
    let doneText: String
    /// True: one job per file. False: one job takes the whole selection in its order (merge
    /// PDFs, images to PDF).
    var perFile = true
    var minCount = 1
    var maxCount: Int? = nil
    var role = Role.convert
    /// Types that match `inputTypes` but are not offered (an MP4 is not converted to MP4).
    var excludedTypes: [UTType] = []

    /// The card's route when the default does not read well ("Merge PDFs").
    var routeTitle: String? = nil

    /// What the card says it does: "PNG to JPG", "Compress JPG".
    var route: String {
        routeTitle ?? (role == .compress ? "Compress \(inputTitle)" : "\(inputTitle) to \(nameSuffix)")
    }

    static func image(_ from: ImageFormat, to: ImageFormat) -> ConvertAction {
        ConvertAction(
            id: "image.\(from.fileExtension).\(to.fileExtension)", title: "Convert to \(to.title)", inputTitle: from.title,
            inputTypes: [from.type], backend: .imageIO, operation: .image(to), nameSuffix: to.title,
            outputExtension: to.fileExtension, doneText: "Converted to \(to.title)"
        )
    }

    static func compressImage(_ format: ImageFormat) -> ConvertAction {
        ConvertAction(
            id: "image.\(format.fileExtension).compress", title: "Compress", inputTitle: format.title,
            inputTypes: [format.type], backend: .imageIO, operation: .compressImage(format), nameSuffix: "compressed",
            outputExtension: format.fileExtension, doneText: "Compressed", role: .compress
        )
    }

    static let pngToJPG = image(.png, to: .jpeg)
    static let pngToHEIC = image(.png, to: .heic)
    static let jpgToPNG = image(.jpeg, to: .png)
    static let jpgToHEIC = image(.jpeg, to: .heic)
    static let heicToJPG = image(.heic, to: .jpeg)
    static let heicToPNG = image(.heic, to: .png)
    static let compressJPG = compressImage(.jpeg)
    static let compressPNG = compressImage(.png)
    static let compressHEIC = compressImage(.heic)

    static let images: [ConvertAction] = [
        pngToJPG, pngToHEIC, compressPNG, jpgToPNG, jpgToHEIC, compressJPG, heicToJPG, heicToPNG, compressHEIC,
    ]

    static let mergePDFs = ConvertAction(
        id: "pdf.merge", title: "Merge PDFs", inputTitle: "PDF", inputTypes: [.pdf], backend: .pdfKit,
        operation: .mergePDFs, nameSuffix: "merged", outputExtension: "pdf", doneText: "Merged PDFs",
        perFile: false, minCount: 2, routeTitle: "Merge PDFs"
    )

    static let imagesToPDF = ConvertAction(
        id: "pdf.images", title: "Make a PDF", inputTitle: "Images", inputTypes: [.png, .jpeg, .heic], backend: .pdfKit,
        operation: .imagesToPDF, nameSuffix: "PDF", outputExtension: "pdf", doneText: "Converted to PDF",
        perFile: false
    )

    /// The output is a folder: no extension.
    static let pdfToImages = ConvertAction(
        id: "pdf.png", title: "Convert to PNG", inputTitle: "PDF", inputTypes: [.pdf], backend: .pdfKit,
        operation: .pdfToImages, nameSuffix: "PNG", outputExtension: "", doneText: "Converted to PNG"
    )

    static let compressPDF = ConvertAction(
        id: "pdf.compress", title: "Compress", inputTitle: "PDF", inputTypes: [.pdf], backend: .pdfKit,
        operation: .compressPDF, nameSuffix: "compressed", outputExtension: "pdf", doneText: "Compressed", role: .compress
    )

    static let pdfs: [ConvertAction] = [mergePDFs, pdfToImages, compressPDF]

    static let videoToMP4 = ConvertAction(
        id: "media.video.mp4", title: "Convert to MP4", inputTitle: "Video", inputTypes: [.movie], backend: .ffmpeg,
        operation: .media(.mp4), nameSuffix: "MP4", outputExtension: "mp4", doneText: "Converted to MP4",
        excludedTypes: [.mpeg4Movie]
    )

    static let videoToMP3 = ConvertAction(
        id: "media.video.mp3", title: "Audio as MP3", inputTitle: "Video", inputTypes: [.movie], backend: .ffmpeg,
        operation: .media(.mp3), nameSuffix: "MP3", outputExtension: "mp3", doneText: "Converted to MP3"
    )

    static let videoToM4A = ConvertAction(
        id: "media.video.m4a", title: "Audio as M4A", inputTitle: "Video", inputTypes: [.movie], backend: .ffmpeg,
        operation: .media(.m4a), nameSuffix: "M4A", outputExtension: "m4a", doneText: "Converted to M4A"
    )

    /// Compress keeps the container (ffmpeg picks it by the output's extension): MP4 and M4V
    /// stay MP4, MOV stays MOV, both H.264/AAC. Other containers (WebM, AVI, ...) cannot hold
    /// that pair as they are, so they get no Compress (Convert to MP4 still).
    static let compressVideo = ConvertAction(
        id: "media.video.compress", title: "Compress", inputTitle: "video", inputTypes: [.mpeg4Movie], backend: .ffmpeg,
        operation: .media(.compressedVideo), nameSuffix: "compressed", outputExtension: "mp4", doneText: "Compressed",
        role: .compress
    )

    static let compressMOV = ConvertAction(
        id: "media.mov.compress", title: "Compress", inputTitle: "video", inputTypes: [.quickTimeMovie], backend: .ffmpeg,
        operation: .media(.compressedVideo), nameSuffix: "compressed", outputExtension: "mov", doneText: "Compressed",
        role: .compress
    )

    static let mp3ToM4A = ConvertAction(
        id: "media.mp3.m4a", title: "Convert to M4A", inputTitle: "MP3", inputTypes: [.mp3], backend: .ffmpeg,
        operation: .media(.m4a), nameSuffix: "M4A", outputExtension: "m4a", doneText: "Converted to M4A"
    )

    static let m4aToMP3 = ConvertAction(
        id: "media.m4a.mp3", title: "Convert to MP3", inputTitle: "M4A", inputTypes: [.mpeg4Audio], backend: .ffmpeg,
        operation: .media(.mp3), nameSuffix: "MP3", outputExtension: "mp3", doneText: "Converted to MP3"
    )

    static let media: [ConvertAction] = [videoToMP4, videoToMP3, videoToM4A, compressVideo, compressMOV, mp3ToM4A, m4aToMP3]

    /// In the order the picker lists them.
    /// One item keeps its full name ("notes.txt.zip"); several make "Archive.zip".
    static let zip = ConvertAction(
        id: "archive.zip", title: "Zip", inputTitle: "Files", inputTypes: [.item], backend: .archiver,
        operation: .zip, nameSuffix: "", outputExtension: "zip", doneText: "Zipped",
        perFile: false, role: .zip, routeTitle: "Zip"
    )

    /// Compress for whatever has no Compress of its own.
    static let compressAsZip = ConvertAction(
        id: "archive.compress", title: "Compress", inputTitle: "file", inputTypes: [.item], backend: .archiver,
        operation: .zip, nameSuffix: "compressed", outputExtension: "zip", doneText: "Compressed",
        role: .compress, excludedTypes: [.png, .jpeg, .heic, .pdf, .movie, .archive]
    )

    /// The output is a folder (or the zip's single item).
    static let unzip = ConvertAction(
        id: "archive.unzip", title: "Unzip", inputTitle: "ZIP", inputTypes: [.zip], backend: .archiver,
        operation: .unzip, nameSuffix: "", outputExtension: "", doneText: "Unzipped",
        role: .unzip, routeTitle: "Unzip"
    )

    static let archives: [ConvertAction] = [unzip, compressAsZip, zip]

    static func officePDF(_ app: OfficeApp) -> ConvertAction {
        ConvertAction(
            id: "office.\(app.fileExtension).pdf", title: "Convert to PDF", inputTitle: app.fileExtension.uppercased(),
            inputTypes: [app.type], backend: .office(app), operation: .officePDF(app), nameSuffix: "PDF",
            outputExtension: "pdf", doneText: "Converted to PDF"
        )
    }

    static let office: [ConvertAction] = OfficeApp.allCases.map(officePDF)

    /// In the order the picker lists them; an Office file's PDF export comes first.
    static let all: [ConvertAction] = office + images + [imagesToPDF] + pdfs + media + archives

    func accepts(_ type: UTType) -> Bool {
        inputTypes.contains { type.conforms(to: $0) } && !excludedTypes.contains { type.conforms(to: $0) }
    }

    static func == (a: ConvertAction, b: ConvertAction) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Maps a selection (its files' types and count, in selection order) to the actions on offer,
/// and keeps the last choice per type under `module.shelf.convert.<type>`. An action shows
/// only while its backend is available; a remembered choice is checked again against each new
/// selection, so a stale one is never pre-highlighted.
final class ConvertCatalogue {
    static let defaultsPrefix = "module.shelf.convert."

    let registered: [ConvertAction]
    private let isAvailable: (ConvertBackend) -> Bool
    private let defaults: UserDefaults?
    /// Used when there are no defaults (tests, previews).
    private var memory: [String: String] = [:]

    init(
        actions: [ConvertAction] = ConvertAction.all,
        isAvailable: @escaping (ConvertBackend) -> Bool = { _ in true },
        defaults: UserDefaults? = nil
    ) {
        registered = actions
        self.isAvailable = isAvailable
        self.defaults = defaults
    }

    /// The actions for these files, in registration order.
    func actions(for files: [URL]) -> [ConvertAction] {
        guard !files.isEmpty else { return [] }
        let types = files.map(Self.type(of:))
        return registered.filter { action in
            files.count >= action.minCount
                && files.count <= (action.maxCount ?? .max)
                && types.allSatisfy { type in type.map { action.accepts($0) } ?? false }
                && isAvailable(action.backend)
        }
    }

    /// For the picker: why actions that would fit this selection are hidden ("Install ffmpeg
    /// ..."), one line per missing backend.
    func missingNotes(for files: [URL]) -> [String] {
        guard !files.isEmpty else { return [] }
        let types = files.map(Self.type(of:))
        var notes: [String] = []
        for action in registered where !isAvailable(action.backend) {
            guard files.count >= action.minCount, files.count <= (action.maxCount ?? .max),
                  types.allSatisfy({ type in type.map { action.accepts($0) } ?? false }),
                  let note = action.backend.missingNote, !notes.contains(note)
            else { continue }
            notes.append(note)
        }
        return notes
    }

    /// Office files take their PDF export at once: the Office -> PDF
    /// action when the whole selection is one Office type and its app is installed.
    func smartDefault(for files: [URL]) -> ConvertAction? {
        actions(for: files).first { if case .officePDF = $0.operation { true } else { false } }
    }

    /// The selection's Compress action, if it has one.
    func compressAction(for files: [URL]) -> ConvertAction? {
        actions(for: files).first { $0.role == .compress }
    }

    /// The selection's type for the remembered choice: the shared type's usual extension
    /// ("png", "jpeg"); "mixed" when the files differ; nil for no files or unknown types.
    static func typeKey(for files: [URL]) -> String? {
        let types = files.map(type(of:))
        guard let first = types.first, let type = first else { return nil }
        guard types.allSatisfy({ $0 == type }) else { return "mixed" }
        return type.preferredFilenameExtension ?? type.identifier
    }

    /// The last action chosen for this selection's type, if it is still offered for it.
    func remembered(for files: [URL]) -> ConvertAction? {
        guard let key = Self.typeKey(for: files).map({ Self.defaultsPrefix + $0 }) else { return nil }
        let id = defaults.map { $0.string(forKey: key) } ?? memory[key]
        return actions(for: files).first { $0.id == id }
    }

    /// Keeps `action` as this type's choice; ignored when it is not offered for the selection.
    func remember(_ action: ConvertAction, for files: [URL]) {
        guard actions(for: files).contains(action),
              let key = Self.typeKey(for: files).map({ Self.defaultsPrefix + $0 })
        else { return }
        if let defaults { defaults.set(action.id, forKey: key) } else { memory[key] = action.id }
    }

    /// The type from the name's extension; a folder without a known extension is a folder; an
    /// existing regular file with no extension or an unknown one is generic data, so Zip and
    /// Compress (zip) are offered for it.
    static func type(of url: URL) -> UTType? {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), !type.isDynamic { return type }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if url.hasDirectoryPath || values?.isDirectory == true {
            return .folder
        }
        if values?.isRegularFile == true { return .data }
        return ext.isEmpty ? nil : UTType(filenameExtension: ext)
    }
}
