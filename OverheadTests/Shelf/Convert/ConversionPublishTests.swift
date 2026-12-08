import Foundation
import Testing
@testable import Overhead

struct ConversionPublishTests {
    private let temp: TempDir
    private let out: URL
    private let ledger: URL

    init() throws {
        temp = try TempDir()
        out = temp.url.appendingPathComponent("out", isDirectory: true)
        ledger = temp.url.appendingPathComponent("Convert", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }

    private func staged(_ text: String) throws -> URL {
        let folder = temp.url.appendingPathComponent("staged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("result.jpg")
        try Data(text.utf8).write(to: file)
        return file
    }

    private func contents(_ name: String) throws -> String {
        try String(contentsOf: out.appendingPathComponent(name), encoding: .utf8)
    }

    @Test func namesCarryTheSuffixThenANumber() {
        #expect(ConversionPublisher.name(base: "photo", suffix: "JPG", ext: "jpg", number: 1) == "photo (JPG).jpg")
        #expect(ConversionPublisher.name(base: "photo", suffix: "JPG", ext: "jpg", number: 2) == "photo (JPG) 2.jpg")
        #expect(ConversionPublisher.name(base: "photo", suffix: "compressed", ext: "jpg", number: 3) == "photo (compressed) 3.jpg")
    }

    @Test func aNameWithoutASuffixIsTheBaseThenANumber() {
        #expect(ConversionPublisher.name(base: "Report", suffix: "", ext: "zip", number: 1) == "Report.zip")
        #expect(ConversionPublisher.name(base: "Report", suffix: "", ext: "zip", number: 2) == "Report 2.zip")
        #expect(ConversionPublisher.name(base: "Report", suffix: "", ext: "", number: 2) == "Report 2")
    }

    @Test func aFolderIsPublishedWholeUnderAFreeName() throws {
        try FileManager.default.createDirectory(at: out.appendingPathComponent("Report"), withIntermediateDirectories: true)
        let folder = temp.url.appendingPathComponent("staged/Report", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: folder.appendingPathComponent("a.txt"))
        let url = try ConversionPublisher.publish(folder, into: out, base: "Report", suffix: "", ext: "")
        #expect(url.lastPathComponent == "Report 2")
        #expect(try String(contentsOf: url.appendingPathComponent("a.txt"), encoding: .utf8) == "inside")
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Report").path).isEmpty)
    }

    @Test func publishingNeverOverwritesAndCountsUp() throws {
        try Data("old".utf8).write(to: out.appendingPathComponent("photo (JPG).jpg"))
        let first = try ConversionPublisher.publish(staged("one"), into: out, base: "photo", suffix: "JPG", ext: "jpg")
        #expect(first.lastPathComponent == "photo (JPG) 2.jpg")
        let second = try ConversionPublisher.publish(staged("two"), into: out, base: "photo", suffix: "JPG", ext: "jpg")
        #expect(second.lastPathComponent == "photo (JPG) 3.jpg")
        #expect(try contents("photo (JPG).jpg") == "old")
        #expect(try contents("photo (JPG) 2.jpg") == "one")
        #expect(try contents("photo (JPG) 3.jpg") == "two")
    }

    @Test func theFirstFreeNameHasNoNumber() throws {
        let url = try ConversionPublisher.publish(staged("one"), into: out, base: "photo", suffix: "JPG", ext: "jpg")
        #expect(url.lastPathComponent == "photo (JPG).jpg")
        #expect(try contents("photo (JPG).jpg") == "one")
    }

    @Test func jobsRacingForOneNameEachGetTheirOwn() throws {
        try Data("old".utf8).write(to: out.appendingPathComponent("photo (JPG).jpg"))
        let count = 12
        let files = try (0..<count).map { try staged("job \($0)") }
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let url = try? ConversionPublisher.publish(files[index], into: out, base: "photo", suffix: "JPG", ext: "jpg")
            results.add(index, url)
        }
        let published = results.all
        #expect(published.count == count)
        #expect(Set(published.values.map(\.lastPathComponent)).count == count)
        #expect(!published.values.contains { $0.lastPathComponent == "photo (JPG).jpg" })
        for (index, url) in published {
            #expect(try String(contentsOf: url, encoding: .utf8) == "job \(index)")
        }
        #expect(try contents("photo (JPG).jpg") == "old")
    }

    @Test func stagingIsAHiddenFolderInTheDestinationAndLeavesNoTrace() throws {
        let id = UUID()
        let staging = try ConversionStaging.make(for: id, in: out, ledger: ledger)
        #expect(staging.deletingLastPathComponent().standardizedFileURL == out.standardizedFileURL)
        #expect(staging.lastPathComponent.hasPrefix("."))
        #expect(FileManager.default.fileExists(atPath: staging.path))
        ConversionStaging.discard(staging, id: id, ledger: ledger)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: ledger.path)) ?? []).isEmpty)
    }

    @Test func launchCleanupRemovesLeftoverStaging() throws {
        let staging = try ConversionStaging.make(for: UUID(), in: out, ledger: ledger)
        try Data("half".utf8).write(to: staging.appendingPathComponent("result.jpg"))
        // A quit mid-job leaves the folder and its ledger entry behind.
        ConversionStaging.cleanLeftovers(ledger: ledger)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: ledger.path)) ?? []).isEmpty)
        #expect(FileManager.default.fileExists(atPath: out.path))
    }

    @Test func launchCleanupNeverRemovesAPathThatIsNotStaging() throws {
        let precious = out.appendingPathComponent("Precious", isDirectory: true)
        try FileManager.default.createDirectory(at: precious, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        try Data(precious.path.utf8).write(to: ledger.appendingPathComponent("\(UUID().uuidString).staging"))
        ConversionStaging.cleanLeftovers(ledger: ledger)
        #expect(FileManager.default.fileExists(atPath: precious.path))
    }

    @Test func launchCleanupRemovesOnlyTheStagingFolderOfTheEntrysOwnJob() throws {
        let other = out.appendingPathComponent(ConversionStaging.prefix + UUID().uuidString, isDirectory: true)
        let loose = out.appendingPathComponent(ConversionStaging.prefix + "anything", isDirectory: true)
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        for folder in [other, loose] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(folder.path.utf8).write(to: ledger.appendingPathComponent("\(UUID().uuidString).staging"))
        }
        ConversionStaging.cleanLeftovers(ledger: ledger)
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: loose.path))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: ledger.path)) ?? []).isEmpty)
    }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [Int: URL] = [:]

    func add(_ index: Int, _ url: URL?) {
        guard let url else { return }
        lock.withLock { urls[index] = url }
    }

    var all: [Int: URL] { lock.withLock { urls } }
}
