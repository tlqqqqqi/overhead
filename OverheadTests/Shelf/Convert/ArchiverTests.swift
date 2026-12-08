import Foundation
import Testing
@testable import Overhead

/// Writes stored (uncompressed) zips entry by entry, so tests can make what no archiver would:
/// `..` and absolute names, symlink entries, colliding names.
struct ZipWriter {
    enum Entry {
        case file(String, Data)
        case folder(String)
        case link(String, target: String)
        /// A file whose central directory declares `size` through a ZIP64 extra field.
        case declared(String, Data, size: UInt64)
    }

    static func write(_ entries: [Entry], to url: URL) throws {
        var body = Data()
        var central = Data()
        for entry in entries {
            var declared: UInt64?
            if case let .declared(_, _, size) = entry { declared = size }
            let (name, data, mode): (String, Data, UInt32) = switch entry {
            case let .file(name, data), let .declared(name, data, _): (name, data, 0o100644)
            case let .folder(name): (name, Data(), 0o040755)
            case let .link(name, target): (name, Data(target.utf8), 0o120777)
            }
            let nameBytes = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(body.count)
            body.append(le32(0x0403_4B50)); body.append(le16(20)); body.append(le16(0x0800)); body.append(le16(0))
            body.append(le16(0)); body.append(le16(0x21))
            body.append(le32(crc)); body.append(le32(UInt32(data.count))); body.append(le32(UInt32(data.count)))
            body.append(le16(UInt16(nameBytes.count))); body.append(le16(0))
            body.append(nameBytes); body.append(data)
            central.append(le32(0x0201_4B50)); central.append(le16(0x031E)); central.append(le16(20)); central.append(le16(0x0800))
            central.append(le16(0)); central.append(le16(0)); central.append(le16(0x21))
            central.append(le32(crc)); central.append(le32(UInt32(data.count)))
            central.append(le32(declared == nil ? UInt32(data.count) : 0xFFFF_FFFF))
            central.append(le16(UInt16(nameBytes.count))); central.append(le16(declared == nil ? 0 : 12)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(mode << 16)); central.append(le32(offset))
            central.append(nameBytes)
            if let declared { central.append(le16(1)); central.append(le16(8)); central.append(le64(declared)) }
        }
        let start = UInt32(body.count)
        var end = Data()
        end.append(le32(0x0605_4B50)); end.append(le16(0)); end.append(le16(0))
        end.append(le16(UInt16(entries.count))); end.append(le16(UInt16(entries.count)))
        end.append(le32(UInt32(central.count))); end.append(le32(start)); end.append(le16(0))
        try (body + central + end).write(to: url)
    }

    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }
}

struct ArchiverTests {
    private let temp: TempDir
    private let staging: URL
    private let archiver = DittoArchiver()
    private let small = UnzipLimits(maxBytes: 10_000_000, maxEntries: 10_000, maxTime: 120)

    init() throws {
        temp = try TempDir()
        staging = temp.url.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    }

    private func url(_ name: String) -> URL { temp.url.appendingPathComponent(name) }

    private func file(_ name: String, _ text: String = "hello") throws -> URL {
        let url = url(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    // MARK: Zip and list

    @Test func oneFolderIsZippedWithItsParentAndListed() async throws {
        _ = try file("Photos/a.txt", "12345")
        _ = try file("Photos/sub/b.txt")
        let zip = url("Photos.zip")
        try await archiver.zip([url("Photos")], to: zip)
        #expect(await archiver.isValidZip(zip))
        let entries = try await archiver.list(zip)
        #expect(entries.contains(ZipEntry(name: "Photos/a.txt", size: 5)))
        #expect(entries.contains { $0.name == "Photos/sub/" && $0.isFolder })
    }

    @Test func severalItemsSitAtTheTopOfOneArchive() async throws {
        let a = try file("one/a.txt")
        let b = try file("two/b b.txt")
        let zip = staging.appendingPathComponent("Archive.zip")
        try await archiver.zip([a, b], to: zip)
        let names = try await archiver.list(zip).map(\.name)
        #expect(names.sorted() == ["a.txt", "b b.txt"])
        #expect(try self.names(in: staging) == ["Archive.zip"])
    }

    @Test func twoSelectedItemsWithOneNameFail() async throws {
        let a = try file("one/a.txt")
        let b = try file("two/a.txt")
        await #expect(throws: ConversionError("Two selected items are named a.txt")) {
            try await archiver.zip([a, b], to: staging.appendingPathComponent("Archive.zip"))
        }
    }

    // MARK: Unzip

    @Test func aZipOfSeveralItemsBecomesOneFolderNamedAfterIt() async throws {
        let zip = url("Bundle.zip")
        try ZipWriter.write([.file("a.txt", Data("a".utf8)), .folder("sub/"), .file("sub/b.txt", Data("b".utf8))], to: zip)
        let result = try await archiver.unzip(zip, into: staging, limits: small)
        #expect(result.lastPathComponent == "Bundle")
        #expect(try names(in: result) == ["a.txt", "sub"])
        #expect(try String(contentsOf: result.appendingPathComponent("sub/b.txt"), encoding: .utf8) == "b")
    }

    @Test func aZipOfOneFolderBecomesThatFolder() async throws {
        _ = try file("Report/a.txt")
        let zip = url("Report.zip")
        try await archiver.zip([url("Report")], to: zip)
        let result = try await archiver.unzip(zip, into: staging, limits: small)
        #expect(result.lastPathComponent == "Report")
        #expect(try names(in: result) == ["a.txt"])
    }

    @Test(arguments: [
        ("dots", [ZipWriter.Entry.file("../../escape.txt", Data("x".utf8))], "The zip has entries that point outside its folder"),
        ("absolute", [.file("/tmp/abs-escape.txt", Data("x".utf8))], "The zip has entries that point outside its folder"),
        ("case", [.file("Readme.txt", Data("1".utf8)), .file("README.txt", Data("2".utf8))], "Two entries in the zip have the same name: README.txt"),
        ("nfd", [.file("caf\u{E9}.txt", Data("1".utf8)), .file("cafe\u{301}.txt", Data("2".utf8))], "Two entries in the zip have the same name: cafe\u{301}.txt"),
        ("folders", [.file("Docs/a.txt", Data("1".utf8)), .file("docs/b.txt", Data("2".utf8))], "Two entries in the zip have the same name: docs"),
        ("twice", [.file("a.txt", Data("1".utf8)), .file("a.txt", Data("2".utf8))], "Two entries in the zip have the same name: a.txt"),
        ("link", [.link("hosts", target: "/etc/hosts")], "The zip holds links or special files"),
    ])
    func anUnsafeZipFailsAndExtractsNothingOutsideStaging(_ name: String, _ entries: [ZipWriter.Entry], _ reason: String) async throws {
        let zip = url("\(name).zip")
        try ZipWriter.write(entries, to: zip)
        await #expect(throws: ConversionError(reason)) {
            try await archiver.unzip(zip, into: staging, limits: small)
        }
        #expect(try names(in: temp.url) == ["\(name).zip", "staging"].sorted())
        #expect(!FileManager.default.fileExists(atPath: "/tmp/abs-escape.txt"))
    }

    @Test func aZipBombIsRefusedByItsDeclaredSize() async throws {
        let zeros = url("zeros.bin")
        try Data(count: 30_000_000).write(to: zeros)
        let zip = url("bomb.zip")
        try await archiver.zip([zeros], to: zip)
        #expect(ConversionRunner.size(of: zip) < 1_000_000)
        await #expect(throws: ConversionError("The zip would expand past 10 MB")) {
            try await archiver.unzip(zip, into: staging, limits: small)
        }
        #expect(try names(in: staging).isEmpty)
    }

    @Test func declaredSizesThatOverflowWhenAddedAreRefused() async throws {
        let zip = url("wrap.zip")
        let half: UInt64 = 0x4000_0000_0000_0000
        try ZipWriter.write([.declared("a.txt", Data("a".utf8), size: half), .declared("b.txt", Data("b".utf8), size: half)], to: zip)
        await #expect(throws: ConversionError("The zip would expand past 10 MB")) {
            try await archiver.unzip(zip, into: staging, limits: small)
        }
        #expect(try names(in: staging).isEmpty)
    }

    @Test func aDeclaredSizePastTheLargestSignedValueIsClampedNotATrap() throws {
        let zip = url("huge.zip")
        try ZipWriter.write([.declared("a.txt", Data("a".utf8), size: .max)], to: zip)
        #expect(try ZipDirectory.entries(of: zip) == [ZipEntry(name: "a.txt", size: .max)])
    }

    @Test func tooManyEntriesAreRefused() async throws {
        let zip = url("many.zip")
        try ZipWriter.write((0..<12_000).map { .file("f\($0)", Data()) }, to: zip)
        await #expect(throws: ConversionError("The zip has more than 10000 items")) {
            try await archiver.unzip(zip, into: staging, limits: small)
        }
        #expect(try names(in: staging).isEmpty)
    }

    @Test func notAZipFails() async throws {
        let zip = try file("fake.zip", "not a zip")
        await #expect(throws: ConversionError("fake.zip is not a zip that can be read")) {
            try await archiver.unzip(zip, into: staging, limits: small)
        }
    }

    @Test func theCentralDirectoryGivesExactNamesAndSizes() throws {
        let zip = url("names.zip")
        try ZipWriter.write([.file("cafe\u{301}.txt", Data("12345".utf8)), .folder("sub/")], to: zip)
        let entries = try ZipDirectory.entries(of: zip)
        #expect(entries == [ZipEntry(name: "cafe\u{301}.txt", size: 5), ZipEntry(name: "sub/", size: 0)])
        #expect(Array(entries[0].name.unicodeScalars).count == 9)
    }

    /// A ZIP64 end record (at offset 0) with the given directory size and offset, its locator
    /// and a classic end record that defers to it.
    private func zip64(directorySize: UInt64, directoryOffset: UInt64, count: UInt64 = 1) -> Data {
        func le(_ value: UInt64, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }) }
        var record = le(0x0606_4B50, 4) + le(44, 8) + le(45, 2) + le(45, 2) + le(0, 4) + le(0, 4)
        record += le(count, 8) + le(count, 8) + le(directorySize, 8) + le(directoryOffset, 8)
        let locator = le(0x0706_4B50, 4) + le(0, 4) + le(0, 8) + le(1, 4)
        let end = le(0x0605_4B50, 4) + le(0, 2) + le(0, 2) + le(0xFFFF, 2) + le(0xFFFF, 2)
            + le(0xFFFF_FFFF, 4) + le(0xFFFF_FFFF, 4) + le(0, 2)
        return record + locator + end
    }

    @Test(arguments: [
        (UInt64(100), UInt64.max - 10),
        (UInt64(100), UInt64.max),
        (UInt64(0), UInt64.max),
    ])
    func aZip64EndRecordPointingPastTheEndIsUnreadableNotACrash(_ size: UInt64, _ offset: UInt64) throws {
        let zip = url("offset.zip")
        try zip64(directorySize: size, directoryOffset: offset).write(to: zip)
        #expect(throws: ZipDirectory.Unreadable.self) { try ZipDirectory.entries(of: zip) }
    }

    @Test func aZip64EndRecordWithAHugeCountIsUnreadable() throws {
        let zip = url("count.zip")
        try zip64(directorySize: 46, directoryOffset: 0, count: .max).write(to: zip)
        #expect(throws: ZipDirectory.Unreadable.self) { try ZipDirectory.entries(of: zip) }
    }

    @Test func theBoundIsTwoGigabytesOrFreeSpaceLessOneGigabyte() {
        let gb: Int64 = 1_000_000_000
        #expect(UnzipLimits.standard(freeBytes: 100 * gb).maxBytes == 2 * gb)
        #expect(UnzipLimits.standard(freeBytes: 2 * gb).maxBytes == gb)
        #expect(UnzipLimits.standard(freeBytes: gb / 2).maxBytes == 0)
        #expect(UnzipLimits.standard(freeBytes: 0).maxEntries == 10_000)
        #expect(UnzipLimits.standard(freeBytes: 0).maxTime == 120)
    }

    // MARK: Watching ditto (a scripted runner stands in for it)

    private func scripted(dittoWrites bytes: Int, hangs: Bool, status: Int32 = 0) -> ScriptedProcessRunner {
        let runner = ScriptedProcessRunner()
        runner.answer = { name, arguments in
            switch name {
            case "ditto":
                {
                    let target = URL(fileURLWithPath: arguments.last!)
                    try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    try? Data(count: bytes).write(to: target.appendingPathComponent("a.bin"))
                    return .init(status: status, hangs: hangs)
                }()
            default: nil
            }
        }
        return runner
    }

    @Test func dittoIsStoppedWhenTheExtractedBytesPassTheBound() async throws {
        let runner = scripted(dittoWrites: 2_000_000, hangs: true)
        let zip = url("liar.zip")
        try ZipWriter.write([.file("a.bin", Data(count: 10))], to: zip)
        await #expect(throws: ConversionError("The zip would expand past 1 MB")) {
            try await DittoArchiver(runner: runner).unzip(zip, into: staging, limits: UnzipLimits(maxBytes: 1_000_000, maxEntries: 10, maxTime: 30))
        }
        #expect(runner.terminated == 1)
    }

    @Test func dittoIsStoppedPastTheTimeLimit() async throws {
        let runner = scripted(dittoWrites: 1, hangs: true)
        let zip = url("slow.zip")
        try ZipWriter.write([.file("a.bin", Data(count: 10))], to: zip)
        await #expect(throws: ConversionError("The zip took too long to extract")) {
            try await DittoArchiver(runner: runner).unzip(zip, into: staging, limits: UnzipLimits(maxBytes: 1_000_000, maxEntries: 10, maxTime: 0.3))
        }
        #expect(runner.terminated == 1)
    }

    @Test func aZipSwappedAfterTheCheckIsNotWhatGetsExtracted() async throws {
        let zip = url("swap.zip")
        try ZipWriter.write([.file("a.txt", Data("good".utf8))], to: zip)
        let evil = url("evil-source.zip")
        try ZipWriter.write([.file("a.txt", Data("evil".utf8))], to: evil)
        let runner = ScriptedProcessRunner()
        runner.answer = { name, arguments in
            guard name == "ditto" else { return nil }
            // The original changes once the checks are done; then the real ditto runs on
            // whatever the archiver handed it.
            _ = try? FileManager.default.replaceItemAt(zip, withItemAt: evil)
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = arguments
            try? ditto.run()
            ditto.waitUntilExit()
            return .init(status: ditto.terminationStatus)
        }
        let result = try await DittoArchiver(runner: runner).unzip(zip, into: staging, limits: small)
        #expect(try String(contentsOf: result, encoding: .utf8) == "good")
        #expect(try names(in: staging).count == 1, "the private snapshot is removed")
    }

    @Test func aFailedDittoFails() async throws {
        let runner = scripted(dittoWrites: 1, hangs: false, status: 134)
        let zip = url("broken.zip")
        try ZipWriter.write([.file("a.bin", Data(count: 10))], to: zip)
        await #expect(throws: ConversionError("The zip could not be extracted")) {
            try await DittoArchiver(runner: runner).unzip(zip, into: staging, limits: small)
        }
    }

    // MARK: Through the runner

    @Test func anUnsafeZipPublishesNothingAndLeavesNoStaging() async throws {
        let out = temp.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let zip = out.appendingPathComponent("evil.zip")
        try ZipWriter.write([.file("ok.txt", Data("1".utf8)), .link("hosts", target: "/etc/hosts")], to: zip)
        let runner = ConversionRunner(backends: ConversionBackends(), ledger: temp.url.appendingPathComponent("ledger"))
        let end = await runner.run(ConversionWork(id: UUID(), inputs: [zip], action: .unzip, destination: out)) { _ in }
        #expect(end == .failed("The zip holds links or special files"))
        #expect(try names(in: out) == ["evil.zip"])
    }

    @Test func aSafeZipIsPublishedAsOneFolderBesideIt() async throws {
        let out = temp.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out.appendingPathComponent("Bundle"), withIntermediateDirectories: true)
        let zip = out.appendingPathComponent("Bundle.zip")
        try ZipWriter.write([.file("a.txt", Data("a".utf8)), .file("b.txt", Data("b".utf8))], to: zip)
        let runner = ConversionRunner(backends: ConversionBackends(), ledger: temp.url.appendingPathComponent("ledger"))
        let end = await runner.run(ConversionWork(id: UUID(), inputs: [zip], action: .unzip, destination: out)) { _ in }
        #expect(end.doneURL?.standardizedFileURL.path == out.appendingPathComponent("Bundle 2").standardizedFileURL.path)
        #expect(try names(in: out.appendingPathComponent("Bundle 2")) == ["a.txt", "b.txt"])
        #expect(try names(in: out) == ["Bundle", "Bundle 2", "Bundle.zip"])
    }
}

extension ConversionEvent {
    var doneURL: URL? { if case let .done(url) = self { url } else { nil } }
}
