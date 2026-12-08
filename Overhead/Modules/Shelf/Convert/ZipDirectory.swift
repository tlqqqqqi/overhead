import Foundation

/// Reads a zip's central directory (entry names and declared uncompressed sizes) without
/// extracting anything. Used instead of `zipinfo`, which prints bytes 0x80-0x9F as "?" in
/// any locale, so names with combining marks (NFD) could not be compared. Names must be
/// UTF-8 (flag bit 11, or plain bytes that are valid UTF-8); anything else is refused, since
/// a collision check on a guessed encoding proves nothing. ZIP64 counts, offsets and sizes
/// are read.
enum ZipDirectory {
    /// The central directory is refused past this size (10,000 entries need far less).
    static let maxDirectoryBytes = 64 * 1024 * 1024

    struct Unreadable: Error {}

    static func entries(of url: URL) throws -> [ZipEntry] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Unreadable() }
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw Unreadable() }

        // End of central directory: the last 22 bytes plus a comment of up to 65,535.
        let tailLength = min(fileSize, 22 + 65_535)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard let end = lastIndex(of: 0x0605_4B50, in: tail) else { throw Unreadable() }
        var count = UInt64(try u16(tail, end + 10))
        var directorySize = UInt64(try u32(tail, end + 12))
        var directoryOffset = UInt64(try u32(tail, end + 16))

        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF {
            // ZIP64: the locator sits just before the end record.
            guard end >= 20, try u32(tail, end - 20) == 0x0706_4B50 else { throw Unreadable() }
            let recordOffset = try u64(tail, end - 20 + 8)
            guard recordOffset < fileSize else { throw Unreadable() }
            try handle.seek(toOffset: recordOffset)
            let record = try handle.read(upToCount: 56) ?? Data()
            guard try u32(record, 0) == 0x0606_4B50 else { throw Unreadable() }
            count = try u64(record, 32)
            directorySize = try u64(record, 40)
            directoryOffset = try u64(record, 48)
        }
        // Archive-controlled: compared without adding, so no value can overflow.
        guard directorySize <= UInt64(maxDirectoryBytes), directoryOffset <= fileSize,
              directorySize <= fileSize - directoryOffset, count <= directorySize / 46 + 1
        else { throw Unreadable() }
        try handle.seek(toOffset: directoryOffset)
        let directory = try handle.read(upToCount: Int(directorySize)) ?? Data()
        guard directory.count == Int(directorySize) else { throw Unreadable() }

        var entries: [ZipEntry] = []
        var at = 0
        for _ in 0..<count {
            guard try u32(directory, at) == 0x0201_4B50 else { throw Unreadable() }
            let flags = try u16(directory, at + 8)
            var size = UInt64(try u32(directory, at + 24))
            let nameLength = Int(try u16(directory, at + 28))
            let extraLength = Int(try u16(directory, at + 30))
            let commentLength = Int(try u16(directory, at + 32))
            let nameStart = at + 46
            guard nameStart + nameLength + extraLength + commentLength <= directory.count else { throw Unreadable() }
            let nameBytes = directory.subdata(in: nameStart..<nameStart + nameLength)
            guard let name = String(bytes: nameBytes, encoding: .utf8), flags & 0x0800 != 0 || name.utf8.count == nameLength
            else { throw Unreadable() }
            if size == 0xFFFF_FFFF {
                size = try zip64Size(directory, from: nameStart + nameLength, length: extraLength) ?? size
            }
            entries.append(ZipEntry(name: name, size: Int64(clamping: size)))
            at = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// The uncompressed size from the ZIP64 extra field (id 1), the first of its values.
    private static func zip64Size(_ data: Data, from start: Int, length: Int) throws -> UInt64? {
        var at = start
        while at + 4 <= start + length {
            let id = try u16(data, at), size = Int(try u16(data, at + 2))
            if id == 1, size >= 8 { return try u64(data, at + 4) }
            at += 4 + size
        }
        return nil
    }

    private static func lastIndex(of signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for index in stride(from: data.count - 22, through: 0, by: -1) where (try? u32(data, index)) == signature {
            return index
        }
        return nil
    }

    private static func byte(_ data: Data, _ offset: Int) throws -> UInt64 {
        guard offset >= 0, offset < data.count else { throw Unreadable() }
        return UInt64(data[data.startIndex + offset])
    }

    private static func u16(_ data: Data, _ offset: Int) throws -> UInt16 {
        let low = try byte(data, offset), high = try byte(data, offset + 1)
        return UInt16(low | high << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) throws -> UInt32 {
        UInt32(try little(data, offset, 4))
    }

    private static func u64(_ data: Data, _ offset: Int) throws -> UInt64 {
        try little(data, offset, 8)
    }

    private static func little(_ data: Data, _ offset: Int, _ count: Int) throws -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<count {
            let part = try byte(data, offset + index)
            value |= part << (8 * UInt64(index))
        }
        return value
    }
}
