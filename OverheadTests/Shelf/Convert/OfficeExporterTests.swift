import Foundation
import Testing
@testable import Overhead

/// Stands in for osascript: answers each script by what it asks, writes the PDF an export
/// names, and records every script. No real app is ever addressed.
final class FakeScripts: OfficeScripting, @unchecked Sendable {
    private let lock = NSLock()
    private var _scripts: [String] = []
    private var polls = 0
    private var exports = 0
    var scripts: [String] { lock.withLock { _scripts } }

    /// How many polls answer "false" before "true".
    var notReadyPolls = 0
    /// Export answers, in order; the last repeats. nil writes the PDF and succeeds.
    var exportFailures: [ScriptResult?] = [nil]
    var exportDelay: Duration = .zero
    var openDocuments = "0"
    var pollAnswer: ScriptResult?
    /// Sees each script as it runs (the job's files still exist then).
    var onScript: (@Sendable (String) -> Void)?

    func run(_ script: String, timeout: TimeInterval) async -> ScriptResult {
        lock.withLock { _scripts.append(script) }
        onScript?(script)
        if script.contains("return (exists ") {
            if let pollAnswer { return pollAnswer }
            let ready = lock.withLock { () -> Bool in
                polls += 1
                return polls > notReadyPolls
            }
            return .ok(ready ? "true" : "false")
        }
        if script.contains("PDF") {
            let index = lock.withLock { () -> Int in
                defer { exports += 1 }
                return exports
            }
            if exportDelay > .zero { try? await Task.sleep(for: exportDelay) }
            if let failure = exportFailures[min(index, exportFailures.count - 1)] { return failure }
            if let path = Self.pdfPath(in: script) { try? Data("%PDF-1.4 fake".utf8).write(to: URL(fileURLWithPath: path)) }
            return .ok("")
        }
        if script.contains("count ") { return .ok(openDocuments) }
        return .ok("")
    }

    static func pdfPath(in script: String) -> String? {
        guard let range = script.range(of: #"POSIX file "([^"]+\.pdf)""#, options: .regularExpression) else { return nil }
        return String(script[range].dropFirst("POSIX file \"".count).dropLast())
    }

    var quits: Int { scripts.count { $0.contains(" to quit") } }
}

final class FakeLauncher: OfficeLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [(URL, String)] = []
    private var active = 0
    private var _maxActive = 0
    var running: Set<String> = []
    var installed: Set<String> = Set(OfficeApp.allCases.map(\.bundleID))
    var opened: [(URL, String)] { lock.withLock { _opened } }
    /// Sees the file as the app is asked to open it.
    var onOpen: (@Sendable (URL) -> Void)?

    func isInstalled(_ bundleID: String) -> Bool { installed.contains(bundleID) }
    func isRunning(_ bundleID: String) -> Bool { lock.withLock { running.contains(bundleID) } }
    func open(_ file: URL, with bundleID: String) async throws {
        onOpen?(file)
        lock.withLock {
            _opened.append((file, bundleID))
            running.insert(bundleID)
        }
    }
}

final class Reasons: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [String] = []
    var all: [String] { lock.withLock { _all } }
    func add(_ reason: String) { lock.withLock { _all.append(reason) } }
}

struct OfficeExporterTests {
    private let temp: TempDir
    private let folder: URL
    private let scripts = FakeScripts()
    private let launcher = FakeLauncher()

    init() throws {
        temp = try TempDir()
        folder = temp.url.appendingPathComponent("Office", isDirectory: true)
    }

    private func exporter(limit: TimeInterval = 120, notice: TimeInterval = 10) -> OfficeExporter {
        OfficeExporter(
            scripts: scripts, launcher: launcher, folder: folder, queue: OfficeQueue(),
            limit: limit, slowNotice: notice, poll: .milliseconds(10)
        )
    }

    private func document(_ name: String = "Report.docx") throws -> URL {
        let url = temp.url.appendingPathComponent(name)
        try Data("original".utf8).write(to: url)
        return url
    }

    private var output: URL { temp.url.appendingPathComponent("out.pdf") }

    private func leftovers() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    @Test func wordOpensAJobCopyThroughLaunchServicesAndExportsItByName() async throws {
        let input = try document()
        scripts.notReadyPolls = 2
        try await exporter().export(input, app: .word, to: output) { _ in }
        #expect(try String(contentsOf: output, encoding: .utf8) == "%PDF-1.4 fake")
        let (opened, bundle) = try #require(launcher.opened.first)
        #expect(bundle == "com.microsoft.Word")
        #expect(opened.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(opened.lastPathComponent != "Report.docx" && opened.lastPathComponent.hasPrefix("Report "))
        #expect(try String(contentsOf: input, encoding: .utf8) == "original")
        let export = try #require(scripts.scripts.first { $0.contains("save as") })
        #expect(export.contains("document \"\(opened.lastPathComponent)\""))
        #expect(export.contains("close theDoc saving no"))
        #expect(FakeScripts.pdfPath(in: export)?.hasPrefix(folder.path) == true)
        #expect(leftovers().isEmpty)
    }

    @Test func everyAppExportsByExplicitReferenceWithItsOwnVerb() async throws {
        let verbs: [OfficeApp: String] = [
            .word: "save as theDoc file name", .powerpoint: "save thePres in", .excel: "save workbook as theBook filename",
            .pages: "export theDoc to", .keynote: "export theDoc to", .numbers: "export theDoc to",
        ]
        for app in OfficeApp.allCases {
            let input = try document("In.\(app.fileExtension)")
            let out = temp.url.appendingPathComponent("\(app).pdf")
            try await exporter().export(input, app: app, to: out) { _ in }
            #expect(FileManager.default.fileExists(atPath: out.path), "\(app)")
            let export = try #require(scripts.scripts.last { $0.contains("PDF") })
            #expect(export.contains(verbs[app]!), "\(app)")
            #expect(export.contains("tell application id \"\(app.bundleID)\""))
            #expect(export.range(of: #"\bset [a-z] to\b"#, options: .regularExpression) == nil, "one-letter names break PowerPoint")
        }
        // iWork opens its copy through AppleScript (the proven route); Microsoft's through Launch Services.
        #expect(Set(launcher.opened.map(\.1)) == ["com.microsoft.Word", "com.microsoft.Powerpoint", "com.microsoft.Excel"])
    }

    @Test func anAppTheJobLaunchedIsQuitWhenItHasNoOtherDocument() async throws {
        try await exporter().export(try document(), app: .word, to: output) { _ in }
        #expect(scripts.quits == 1)
    }

    @Test func anAppThatWasRunningIsNeverQuit() async throws {
        launcher.running = ["com.microsoft.Word"]
        try await exporter().export(try document(), app: .word, to: output) { _ in }
        #expect(scripts.quits == 0)
        #expect(!scripts.scripts.contains { $0.contains("count ") })
    }

    @Test func anAppWithAnotherDocumentOpenIsNotQuit() async throws {
        scripts.openDocuments = "1"
        try await exporter().export(try document(), app: .word, to: output) { _ in }
        #expect(scripts.quits == 0)
    }

    @Test func notReadyAfterAColdLaunchIsRetried() async throws {
        scripts.exportFailures = [.failed(code: -1708, message: "Microsoft Word got an error: document doesn't understand the save as message."), nil]
        try await exporter().export(try document(), app: .word, to: output) { _ in }
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(scripts.scripts.count { $0.contains("save as") } == 2)
    }

    @Test func aDenialSaysHowToAllowIt() async throws {
        scripts.pollAnswer = .failed(code: -1743, message: "Not authorized to send Apple events to Microsoft Word.")
        await #expect(throws: ConversionError(
            "Overhead isn't allowed to control Word. Allow it in System Settings > Privacy & Security > Automation."
        )) {
            try await exporter().export(try document(), app: .word, to: output) { _ in }
        }
        #expect(leftovers().isEmpty)
    }

    @Test func anotherErrorIsReportedInOneLine() async throws {
        scripts.exportFailures = [.failed(code: -50, message: "Microsoft Excel got an error: Parameter error.")]
        await #expect(throws: ConversionError("Excel couldn't export Report.xlsx: Parameter error.")) {
            try await exporter().export(try document("Report.xlsx"), app: .excel, to: output) { _ in }
        }
    }

    @Test func anAppThatNeverAnswersTimesOutAndLeavesNothing() async throws {
        scripts.notReadyPolls = .max
        await #expect(throws: ConversionError("Word took longer than 2 minutes")) {
            try await exporter(limit: 0.3).export(try document(), app: .word, to: output) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(leftovers().isEmpty)
        #expect(scripts.scripts.contains { $0.contains("close document") })
    }

    @Test func aLateResultIsDiscarded() async throws {
        scripts.exportDelay = .milliseconds(500)
        await #expect(throws: ConversionError("Word took longer than 2 minutes")) {
            try await exporter(limit: 0.2).export(try document(), app: .word, to: output) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(leftovers().isEmpty)
    }

    @Test func aLongWaitSaysTheAppMayBeAskingForAccess() async throws {
        scripts.notReadyPolls = 30
        let reasons = Reasons()
        try await exporter(notice: 0.1).export(try document(), app: .word, to: output) { reasons.add($0) }
        #expect(reasons.all.first == "Opening in Word")
        #expect(reasons.all.contains("Word may be asking for access to the Convert folder"))
    }

    @Test func exportsAreSerializedPerApp() async throws {
        scripts.exportDelay = .milliseconds(150)
        let queue = OfficeQueue()
        func make() -> OfficeExporter {
            OfficeExporter(scripts: scripts, launcher: launcher, folder: folder, queue: queue, limit: 30, slowNotice: 10, poll: .milliseconds(10))
        }
        let a = try document("A.docx"), b = try document("B.docx")
        let clock = ContinuousClock()
        let start = clock.now
        let one = make(), two = make()
        let outA = temp.url.appendingPathComponent("a.pdf"), outB = temp.url.appendingPathComponent("b.pdf")
        async let first: Void = one.export(a, app: .word, to: outA) { _ in }
        async let second: Void = two.export(b, app: .word, to: outB) { _ in }
        _ = try await (first, second)
        #expect(clock.now - start >= .milliseconds(300))
    }

    /// What lstat says the item at `path` is, links not followed.
    private static func kind(_ path: String) -> mode_t {
        var info = stat()
        guard lstat(path, &info) == 0 else { return 0 }
        return info.st_mode & S_IFMT
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _kinds: [mode_t] = []
        var kinds: [mode_t] { lock.withLock { _kinds } }
        func add(_ kind: mode_t) { lock.withLock { _kinds.append(kind) } }
    }

    @Test func aLinkedDocumentIsCopiedAsARealFileAndTheOriginalIsUntouched() async throws {
        let original = try document("Real.docx")
        let link = temp.url.appendingPathComponent("Link.docx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let seen = Seen()
        launcher.onOpen = { seen.add(Self.kind($0.path)) }
        try await exporter().export(link, app: .word, to: output) { _ in }
        #expect(seen.kinds == [S_IFREG])
        #expect(Self.kind(original.path) == S_IFREG)
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        #expect(Self.kind(link.path) == S_IFLNK)
    }

    @Test func aLinkedIWorkPackageIsCopiedAsARealFolder() async throws {
        let package = temp.url.appendingPathComponent("Real.pages", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data("index".utf8).write(to: package.appendingPathComponent("Index.zip"))
        let link = temp.url.appendingPathComponent("Link.pages")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: package)
        let seen = Seen()
        scripts.onScript = { script in
            guard let range = script.range(of: #"set inFile to POSIX file "([^"]+)""#, options: .regularExpression) else { return }
            let path = String(script[range].dropFirst("set inFile to POSIX file \"".count).dropLast())
            seen.add(Self.kind(path))
        }
        try await exporter().export(link, app: .pages, to: output) { _ in }
        #expect(seen.kinds == [S_IFDIR])
        #expect(try String(contentsOf: package.appendingPathComponent("Index.zip"), encoding: .utf8) == "index")
    }

    @Test func aLinkToSomethingElseIsRefused() async throws {
        let folder = temp.url.appendingPathComponent("NotADoc", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = temp.url.appendingPathComponent("Folder.docx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        await #expect(throws: ConversionError("Couldn't read Folder.docx")) {
            try await exporter().export(link, app: .word, to: output) { _ in }
        }
        #expect(launcher.opened.isEmpty)
    }

    @Test func onlyLeftoverJobFilesAreRemovedFromTheOfficeFolder() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = ["Report 1A2B3C4D.docx", "Report 1A2B3C4D.docx.pdf", "My Notes 0f9e8d7c.docx"]
        let kept = ["Report.docx", "Notes.docx.pdf", "Report 1A2B3C4.docx", "Report 1A2B3C4G.docx", "Report-1A2B3C4D.docx", "Other 1A2B3C4D.xlsx"]
        for name in stale + kept { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        try await exporter().export(try document(), app: .word, to: output) { _ in }
        #expect(leftovers().sorted() == kept.sorted())
    }

    @Test func namesAreEscapedForAppleScript() {
        #expect(OfficeExporter.quoted(#"a "b" \c"#) == #""a \"b\" \\c""#)
    }
}

/// Exports with the real apps; run only by hand with OVERHEAD_OFFICE_SMOKE=1. It
/// launches Word.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OVERHEAD_OFFICE_SMOKE"] == "1"))
struct OfficeSmokeTests {
    @Test func aDocxBecomesAPDFThroughWord() async throws {
        let temp = try TempDir()
        let text = temp.url.appendingPathComponent("Smoke.txt")
        try Data("Overhead smoke".utf8).write(to: text)
        let make = Process()
        make.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        make.arguments = ["-convert", "docx", text.path]
        try make.run()
        make.waitUntilExit()
        let output = temp.url.appendingPathComponent("Smoke.pdf")
        try await OfficeExporter().export(temp.url.appendingPathComponent("Smoke.docx"), app: .word, to: output) { _ in }
        #expect(PDFKitTool().isValid(output))
    }
}
