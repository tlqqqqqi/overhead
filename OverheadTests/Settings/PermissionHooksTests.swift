import Foundation
import Testing
@testable import Overhead

/// The features that learn a permission's answer on their own record it for the Permissions
/// page: osascript runs (Automation) and the Focus store read (Full Disk Access).
struct PermissionHooksTests {
    final class Outcomes: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func add(_ value: Bool) { lock.withLock { values.append(value) } }
        var all: [Bool] { lock.withLock { values } }
    }

    // MARK: osascript

    @Test(arguments: [
        (Int32(0), "true", "", Optional(true)),
        (0, "", "", nil),
        (1, "", "execution error: Not authorized to send Apple events to Spotify. (-1743)", false),
        (1, "", "execution error: Spotify got an error: Can't get current track. (-1728)", nil),
    ] as [(Int32, String, String, Bool?)])
    func anOsascriptRunTellsWhetherAutomationWasAllowed(status: Int32, output: String, error: String, allowed: Bool?) {
        #expect(OsascriptRunner.automation(status: status, output: output, error: error) == allowed)
    }

    @Test func aDeniedRunIsReported() {
        let outcomes = Outcomes()
        let runner = OsascriptRunner(
            executable: "/bin/sh",
            arguments: { _ in ["-c", "echo 'execution error: Not authorized to send Apple events to Spotify. (-1743)' >&2; exit 1"] },
            onAutomation: { outcomes.add($0) })
        #expect(runner.run("x") == nil)
        #expect(outcomes.all == [false])
    }

    @Test func anAnsweredRunIsReportedAndAnEmptyOneIsNot() {
        let outcomes = Outcomes()
        let answered = OsascriptRunner(executable: "/bin/sh", arguments: { _ in ["-c", "echo true"] },
                                       onAutomation: { outcomes.add($0) })
        let empty = OsascriptRunner(executable: "/bin/sh", arguments: { _ in ["-c", "exit 0"] },
                                    onAutomation: { outcomes.add($0) })
        #expect(answered.run("x") == "true")
        #expect(empty.run("x") == "")
        #expect(outcomes.all == [true])
    }

    // MARK: Focus store

    @MainActor @Test func aReadableFocusStoreRecordsAllowed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("{}".utf8).write(to: folder.appendingPathComponent(FocusStore.assertionsFile))
        try Data("{}".utf8).write(to: folder.appendingPathComponent(FocusStore.configurationsFile))
        var outcomes: [Bool] = []
        let watcher = FocusWatcher(folder: folder, onAccess: { outcomes.append($0) })
        #expect(watcher.read() != nil)
        #expect(outcomes == [true])
    }

    @MainActor @Test func aBlockedFocusStoreRecordsDeniedAndAMissingOneNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent(FocusStore.assertionsFile))
        try Data("{}".utf8).write(to: folder.appendingPathComponent(FocusStore.configurationsFile))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        var outcomes: [Bool] = []
        #expect(FocusWatcher(folder: folder, onAccess: { outcomes.append($0) }).read() == nil)
        #expect(outcomes == [false])

        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(FocusWatcher(folder: missing, onAccess: { outcomes.append($0) }).read() == nil)
        #expect(outcomes == [false], "a missing store says nothing about the permission")
    }
}
