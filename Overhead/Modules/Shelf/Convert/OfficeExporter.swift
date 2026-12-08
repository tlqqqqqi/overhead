import AppKit
import Foundation
import UniformTypeIdentifiers

/// The apps that export to PDF for Convert: only the routes the spike proved
///.
enum OfficeApp: String, CaseIterable, Hashable, Sendable {
    case word, powerpoint, excel, pages, keynote, numbers

    var bundleID: String {
        switch self {
        case .word: "com.microsoft.Word"
        case .powerpoint: "com.microsoft.Powerpoint"
        case .excel: "com.microsoft.Excel"
        case .pages: "com.apple.iWork.Pages"
        case .keynote: "com.apple.iWork.Keynote"
        case .numbers: "com.apple.iWork.Numbers"
        }
    }

    var title: String {
        switch self {
        case .word: "Word"
        case .powerpoint: "PowerPoint"
        case .excel: "Excel"
        case .pages: "Pages"
        case .keynote: "Keynote"
        case .numbers: "Numbers"
        }
    }

    /// The one input type each app exports.
    var fileExtension: String {
        switch self {
        case .word: "docx"
        case .powerpoint: "pptx"
        case .excel: "xlsx"
        case .pages: "pages"
        case .keynote: "key"
        case .numbers: "numbers"
        }
    }

    var isMicrosoft: Bool { [.word, .powerpoint, .excel].contains(self) }

    /// Its Automation row on the Permissions page.
    var permission: PermissionID {
        switch self {
        case .word: .automationWord
        case .powerpoint: .automationPowerPoint
        case .excel: .automationExcel
        case .pages: .automationPages
        case .keynote: .automationKeynote
        case .numbers: .automationNumbers
        }
    }

    var type: UTType { UTType(filenameExtension: fileExtension) ?? .data }
}

/// Exports an Office or iWork document to PDF with its own app.
protocol OfficeExporting: Sendable {
    /// `waiting` gets what the card shows while the app opens ("Opening in Word").
    func export(_ input: URL, app: OfficeApp, to output: URL, waiting: @escaping @Sendable (String) async -> Void) async throws
}

/// The answer of one AppleScript run.
enum ScriptResult: Equatable, Sendable {
    case ok(String)
    /// AppleScript's error number when it printed one ("(-1743)").
    case failed(code: Int?, message: String)
    case timedOut
}

protocol OfficeScripting: Sendable {
    func run(_ script: String, timeout: TimeInterval) async -> ScriptResult
}

protocol OfficeLaunching: Sendable {
    func isInstalled(_ bundleID: String) -> Bool
    func isRunning(_ bundleID: String) -> Bool
    /// Opens `file` in the app as a Finder double-click does, without bringing it forward.
    func open(_ file: URL, with bundleID: String) async throws
}

/// AppleScript through `/usr/bin/osascript` as a child process (never in-process, see
/// `OsascriptRunner`), with its error text kept for the error number.
struct OsascriptScripts: OfficeScripting {
    var runner: any ProcessRunning = SystemProcessRunner()
    var osascript = URL(fileURLWithPath: "/usr/bin/osascript")

    func run(_ script: String, timeout: TimeInterval) async -> ScriptResult {
        let work = Task { try await ConvertProcess.run(runner, osascript, ["-e", script]) }
        let timer = Task {
            try await Task.sleep(for: .seconds(max(timeout, 0.1)))
            work.cancel()
        }
        let ended = try? await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        let timedOut = work.isCancelled && !Task.isCancelled
        timer.cancel()
        if timedOut { return .timedOut }
        guard let ended else { return .failed(code: nil, message: "osascript could not run") }
        if ended.status == 0 { return .ok(ended.stdout.joined(separator: "\n")) }
        let message = ended.stderr.joined(separator: " ")
        return .failed(code: Self.code(in: message), message: Self.reason(in: message))
    }

    /// "... execution error: Word got an error: Parameter error. (-50)" -> -50.
    static func code(in message: String) -> Int? {
        guard let open = message.lastIndex(of: "("), let close = message.lastIndex(of: ")"), open < close else { return nil }
        return Int(message[message.index(after: open)..<close])
    }

    /// The text between "execution error: " and the error number.
    static func reason(in message: String) -> String {
        var text = message
        if let range = text.range(of: "execution error: ") { text = String(text[range.upperBound...]) }
        if let open = text.lastIndex(of: "("), code(in: text) != nil { text = String(text[..<open]) }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

/// Launch Services through NSWorkspace.
struct WorkspaceLauncher: OfficeLaunching {
    func isInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    func open(_ file: URL, with bundleID: String) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw ConversionError("The app is not installed")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration)
    }
}

/// One export at a time per app (two Word exports would race for Word's attention); other
/// apps go on in parallel.
actor OfficeQueue {
    static let shared = OfficeQueue()

    private var busy: Set<OfficeApp> = []
    private var waiters: [OfficeApp: [CheckedContinuation<Void, Never>]] = [:]

    func acquire(_ app: OfficeApp) async {
        if busy.insert(app).inserted { return }
        await withCheckedContinuation { waiters[app, default: []].append($0) }
    }

    func release(_ app: OfficeApp) {
        if var queue = waiters[app], !queue.isEmpty {
            let next = queue.removeFirst()
            waiters[app] = queue
            next.resume()
        } else {
            busy.remove(app)
        }
    }
}

/// Office and iWork to PDF through the user's own apps:
///
/// - The app works on a job-owned copy in one fixed folder (Application Support/Overhead/
///   Convert/Office), never the user's file, and the PDF is written into the same folder:
///   the sandboxed Microsoft apps ask once for access to a folder ("Grant File Access"), so
///   it must not change per job.
/// - Word, PowerPoint and Excel open the copy through Launch Services (no access sheet at
///   open), then the job polls until the app answers for the document by its unique name
///   and exports it by that explicit reference; "doesn't understand" (-1708) right after a
///   cold launch is retried. Pages, Keynote and Numbers open it with AppleScript's `open`,
///   which returns the document (they never ask for access).
/// - Only that document is closed. An app that was running before is never quit; one the
///   job launched is quit only when it has no other document open.
/// - Serialized per app; 120 s in all; a result after the limit is discarded.
struct OfficeExporter: OfficeExporting {
    var scripts: any OfficeScripting = OsascriptScripts()
    var launcher: any OfficeLaunching = WorkspaceLauncher()
    var folder: URL = Self.defaultFolder
    var queue: OfficeQueue = .shared
    var limit: TimeInterval = 120
    /// After this long, the card says the app may be asking for folder access.
    var slowNotice: TimeInterval = 10
    var poll: Duration = .seconds(1)
    /// Hears whether the app let Overhead script it (an answer, or -1743), for the
    /// Permissions page's Last seen.
    var onAutomation: @Sendable (OfficeApp, Bool) -> Void = { PermissionLog.shared.record($0.permission, allowed: $1) }

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Overhead/Convert/Office", isDirectory: true)
    }

    /// AppleScript error numbers.
    static let notAllowed = -1743
    static let notUnderstood = -1708
    static let noSuchObject = -1728

    func export(_ input: URL, app: OfficeApp, to output: URL, waiting: @escaping @Sendable (String) async -> Void) async throws {
        await waiting("Opening in \(app.title)")
        await queue.acquire(app)
        defer { Task { await queue.release(app) } }
        try Task.checkCancellation()

        let started = ContinuousClock.now
        let deadline = started + .seconds(limit)
        let notice = Task {
            try await Task.sleep(for: .seconds(slowNotice))
            await waiting("\(app.title) may be asking for access to the Convert folder")
        }
        defer { notice.cancel() }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        removeStale(app)
        let stem = Self.safeStem(input.deletingPathExtension().lastPathComponent)
        let name = "\(stem) \(UUID().uuidString.prefix(8)).\(app.fileExtension)"
        let copy = folder.appendingPathComponent(name)
        let pdf = folder.appendingPathComponent(name + ".pdf")
        do {
            // The copy must be the job's own: copyItem keeps a link as a link, which would
            // send the app (and the job's "close saving no") to the user's real document.
            let source = input.resolvingSymlinksInPath()
            var info = stat()
            guard lstat(source.path, &info) == 0 else { throw ConversionError("") }
            let kind = info.st_mode & S_IFMT
            // iWork documents can be packages (folders); everything else is one regular file.
            guard kind == S_IFREG || (kind == S_IFDIR && !app.isMicrosoft) else { throw ConversionError("") }
            try FileManager.default.copyItem(at: source, to: copy)
        } catch {
            throw ConversionError("Couldn't read \(input.lastPathComponent)")
        }
        let wasRunning = launcher.isRunning(app.bundleID)

        do {
            try await run(app, copy: copy, pdf: pdf, name: name, input: input, deadline: deadline)
            guard ContinuousClock.now < deadline else { throw tooLong(app) }
            guard FileManager.default.fileExists(atPath: pdf.path) else {
                throw ConversionError("\(app.title) didn't write the PDF")
            }
            try? FileManager.default.removeItem(at: output)
            try FileManager.default.copyItem(at: pdf, to: output)
        } catch {
            await finish(app, name: name, files: [copy, pdf], wasRunning: wasRunning, closeDocument: true)
            throw Task.isCancelled ? CancellationError() : error
        }
        await finish(app, name: name, files: [copy, pdf], wasRunning: wasRunning, closeDocument: false)
    }

    /// Opens and exports, retrying while the app is not ready, until the deadline.
    private func run(_ app: OfficeApp, copy: URL, pdf: URL, name: String, input: URL, deadline: ContinuousClock.Instant) async throws {
        if app.isMicrosoft {
            do {
                try await launcher.open(copy, with: app.bundleID)
            } catch {
                throw ConversionError("Couldn't open \(input.lastPathComponent) in \(app.title)")
            }
        }
        while true {
            try Task.checkCancellation()
            let left = remaining(deadline)
            guard left > 0 else { throw tooLong(app) }
            let result: ScriptResult
            if app.isMicrosoft {
                let ready = await scripts.run(Self.existsScript(app, name: name), timeout: left)
                noteAutomation(app, ready)
                guard case .ok("true") = ready else {
                    try check(ready, app: app, input: input)
                    try await Task.sleep(for: poll)
                    continue
                }
                result = await scripts.run(Self.exportScript(app, name: name, copy: copy, pdf: pdf), timeout: remaining(deadline))
            } else {
                result = await scripts.run(Self.exportScript(app, name: name, copy: copy, pdf: pdf), timeout: left)
            }
            noteAutomation(app, result)
            if case .ok = result { return }
            try check(result, app: app, input: input)
            try await Task.sleep(for: poll)
        }
    }

    /// An answer means the app let Overhead script it; -1743 means it did not. Anything else
    /// says nothing about the permission.
    private func noteAutomation(_ app: OfficeApp, _ result: ScriptResult) {
        switch result {
        case .ok: onAutomation(app, true)
        case let .failed(code, _) where code == Self.notAllowed: onAutomation(app, false)
        default: break
        }
    }

    /// Throws for an answer that will not get better by waiting; returns to retry.
    private func check(_ result: ScriptResult, app: OfficeApp, input: URL) throws {
        switch result {
        case .ok:
            return
        case .timedOut:
            throw tooLong(app)
        case let .failed(code, message):
            if code == Self.notAllowed {
                throw ConversionError(
                    "Overhead isn't allowed to control \(app.title). Allow it in System Settings > Privacy & Security > Automation."
                )
            }
            if code == Self.notUnderstood || code == Self.noSuchObject { return }
            var reason = message
            if let range = reason.range(of: " got an error: ") { reason = String(reason[range.upperBound...]) }
            throw ConversionError("\(app.title) couldn't export \(input.lastPathComponent): \(reason)")
        }
    }

    /// Closes the job's document if it is still open, removes the job's files, and quits an
    /// app the job launched when nothing else is open in it. Runs even when the job was
    /// cancelled, in a task of its own.
    private func finish(_ app: OfficeApp, name: String, files: [URL], wasRunning: Bool, closeDocument: Bool) async {
        let scripts = self.scripts
        let launcher = self.launcher
        await Task {
            if closeDocument, launcher.isRunning(app.bundleID) {
                _ = await scripts.run(Self.closeScript(app, name: name), timeout: 10)
            }
            for file in files { try? FileManager.default.removeItem(at: file) }
            guard !wasRunning, launcher.isRunning(app.bundleID) else { return }
            if case .ok("0") = await scripts.run(Self.countScript(app), timeout: 10) {
                _ = await scripts.run(Self.quitScript(app), timeout: 10)
            }
        }.value
    }

    /// Copies and PDFs a quit or crash left behind for this app; safe inside its lock.
    /// Only names this file makes: "<stem> <8 hex>.<ext>" and that name plus ".pdf".
    private func removeStale(_ app: OfficeApp) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let pattern = "^.+ [0-9A-Fa-f]{8}\\.\(NSRegularExpression.escapedPattern(for: app.fileExtension))(\\.pdf)?$"
        for name in names where name.range(of: pattern, options: .regularExpression) != nil {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func remaining(_ deadline: ContinuousClock.Instant) -> TimeInterval {
        let left = deadline - ContinuousClock.now
        return Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
    }

    private func tooLong(_ app: OfficeApp) -> ConversionError {
        // Names the production limit; tests shorten `limit` only to save time.
        ConversionError("\(app.title) took longer than 2 minutes")
    }

    // MARK: Scripts (never one-letter variable names: `x` is a constant in PowerPoint)

    /// An AppleScript string literal.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Letters, digits, spaces and a few marks; the rest becomes "-".
    static func safeStem(_ stem: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_.()"))
        let cleaned = String(stem.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return cleaned.isEmpty ? "Document" : String(cleaned.prefix(80))
    }

    private static func collection(_ app: OfficeApp) -> String {
        switch app {
        case .powerpoint: "presentation"
        case .excel: "workbook"
        default: "document"
        }
    }

    static func existsScript(_ app: OfficeApp, name: String) -> String {
        "tell application id \(quoted(app.bundleID)) to return (exists \(collection(app)) \(quoted(name)))"
    }

    static func exportScript(_ app: OfficeApp, name: String, copy: URL, pdf: URL) -> String {
        let target = "set outPath to (POSIX file \(quoted(pdf.path))) as string"
        let tell = "tell application id \(quoted(app.bundleID))"
        switch app {
        case .word:
            return """
            \(target)
            \(tell)
            set theDoc to document \(quoted(name))
            save as theDoc file name outPath file format format PDF
            close theDoc saving no
            end tell
            """
        case .powerpoint:
            return """
            \(target)
            \(tell)
            set thePres to presentation \(quoted(name))
            save thePres in outPath as save as PDF
            close thePres saving no
            end tell
            """
        case .excel:
            return """
            \(target)
            \(tell)
            set theBook to workbook \(quoted(name))
            save workbook as theBook filename outPath file format PDF file format
            close theBook saving no
            end tell
            """
        case .pages, .keynote, .numbers:
            return """
            set inFile to POSIX file \(quoted(copy.path))
            set outFile to POSIX file \(quoted(pdf.path))
            \(tell)
            set theDoc to open inFile
            export theDoc to outFile as PDF
            close theDoc saving no
            end tell
            """
        }
    }

    static func closeScript(_ app: OfficeApp, name: String) -> String {
        let item = "\(collection(app)) \(quoted(name))"
        return "tell application id \(quoted(app.bundleID)) to if (exists \(item)) then close \(item) saving no"
    }

    static func countScript(_ app: OfficeApp) -> String {
        "tell application id \(quoted(app.bundleID)) to return (count \(collection(app))s)"
    }

    static func quitScript(_ app: OfficeApp) -> String {
        "tell application id \(quoted(app.bundleID)) to quit"
    }
}
