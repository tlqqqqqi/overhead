import Foundation

/// A JSON value that keeps its objects' key order and its numbers' exact text, so a harness's
/// config can be edited without reshuffling or reformatting what Overhead does not own.
indirect enum HarnessJSONValue: Equatable, Sendable {
    case object([Member])
    case array([HarnessJSONValue])
    case string(String)
    /// The number exactly as written.
    case number(String)
    case bool(Bool)
    case null

    struct Member: Equatable, Sendable {
        var key: String
        var value: HarnessJSONValue
    }

    /// Objects compare as sets of keys (JSON gives key order no meaning); numbers by value.
    static func == (lhs: HarnessJSONValue, rhs: HarnessJSONValue) -> Bool {
        switch (lhs, rhs) {
        case let (.object(a), .object(b)):
            guard a.count == b.count else { return false }
            return a.allSatisfy { member in b.contains { $0.key == member.key && $0.value == member.value } }
        case let (.array(a), .array(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.number(a), .number(b)): return a == b || (Double(a) != nil && Double(a) == Double(b))
        case let (.bool(a), .bool(b)): return a == b
        case (.null, .null): return true
        default: return false
        }
    }

    var objectKeys: [String]? {
        if case let .object(members) = self { return members.map(\.key) }
        return nil
    }

    subscript(key: String) -> HarnessJSONValue? {
        get {
            guard case let .object(members) = self else { return nil }
            return members.first { $0.key == key }?.value
        }
        set {
            guard case var .object(members) = self else { return }
            if let index = members.firstIndex(where: { $0.key == key }) {
                if let newValue { members[index].value = newValue } else { members.remove(at: index) }
            } else if let newValue {
                members.append(Member(key: key, value: newValue))
            }
            self = .object(members)
        }
    }

    /// Every string anywhere inside, keys excluded.
    var allStrings: [String] {
        switch self {
        case let .object(members): members.flatMap(\.value.allStrings)
        case let .array(items): items.flatMap(\.allStrings)
        case let .string(s): [s]
        default: []
        }
    }

    /// Builds a value from a literal tree (`[String: Any]` is avoided so key order stays).
    static func obj(_ members: KeyValuePairs<String, HarnessJSONValue>) -> HarnessJSONValue {
        .object(members.map { Member(key: $0.key, value: $0.value) })
    }
}

/// Strict JSON (RFC 8259) in, `JSON.stringify(value, null, indent)` style out. Anything else,
/// comments and trailing commas included, is refused rather than guessed at.
enum HarnessJSON {
    struct ParseError: Error {}

    static func parse(_ data: Data) throws -> HarnessJSONValue {
        var parser = Parser(bytes: Array(data))
        parser.skipWhitespace()
        let value = try parser.value(depth: 0)
        parser.skipWhitespace()
        guard parser.index == parser.bytes.count else { throw ParseError() }
        return value
    }

    /// The text, ending in a newline.
    static func print(_ value: HarnessJSONValue, indent: String = "  ") -> String {
        var out = ""
        write(value, indent: indent, level: 0, into: &out)
        return out + "\n"
    }

    /// The indent unit a file uses: its first indented line's leading whitespace, or two spaces.
    static func indentUnit(of text: String) -> String {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).dropFirst() {
            let lead = line.prefix { $0 == " " || $0 == "\t" }
            if !lead.isEmpty { return String(lead) }
        }
        return "  "
    }

    private static func write(_ value: HarnessJSONValue, indent: String, level: Int, into out: inout String) {
        let inner = String(repeating: indent, count: level + 1)
        let outer = String(repeating: indent, count: level)
        switch value {
        case let .object(members):
            guard !members.isEmpty else { out += "{}"; return }
            out += "{\n"
            for (i, member) in members.enumerated() {
                out += inner
                writeString(member.key, into: &out)
                out += ": "
                write(member.value, indent: indent, level: level + 1, into: &out)
                out += i == members.count - 1 ? "\n" : ",\n"
            }
            out += outer + "}"
        case let .array(items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "[\n"
            for (i, item) in items.enumerated() {
                out += inner
                write(item, indent: indent, level: level + 1, into: &out)
                out += i == items.count - 1 ? "\n" : ",\n"
            }
            out += outer + "]"
        case let .string(s): writeString(s, into: &out)
        case let .number(n): out += n
        case let .bool(b): out += b ? "true" : "false"
        case .null: out += "null"
        }
    }

    private static func writeString(_ s: String, into out: inout String) {
        out += "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        mutating func skipWhitespace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func expect(_ literal: String) throws {
            for byte in literal.utf8 {
                guard index < bytes.count, bytes[index] == byte else { throw ParseError() }
                index += 1
            }
        }

        mutating func value(depth: Int) throws -> HarnessJSONValue {
            guard depth < 256, index < bytes.count else { throw ParseError() }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                index += 1
                var members: [HarnessJSONValue.Member] = []
                skipWhitespace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
                while true {
                    skipWhitespace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw ParseError() }
                    let key = try string()
                    // Harnesses read the last of duplicate keys; refuse rather than edit the wrong one.
                    guard !members.contains(where: { $0.key == key }) else { throw ParseError() }
                    skipWhitespace()
                    try expect(":")
                    skipWhitespace()
                    members.append(.init(key: key, value: try value(depth: depth + 1)))
                    skipWhitespace()
                    guard index < bytes.count else { throw ParseError() }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    try expect("}")
                    return .object(members)
                }
            case UInt8(ascii: "["):
                index += 1
                var items: [HarnessJSONValue] = []
                skipWhitespace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
                while true {
                    skipWhitespace()
                    items.append(try value(depth: depth + 1))
                    skipWhitespace()
                    guard index < bytes.count else { throw ParseError() }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    try expect("]")
                    return .array(items)
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            default: return .number(try number())
            }
        }

        mutating func number() throws -> String {
            let start = index
            func digits() -> Int {
                let from = index
                while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
                return index - from
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard index < bytes.count else { throw ParseError() }
            if bytes[index] == UInt8(ascii: "0") { index += 1 } else if digits() == 0 { throw ParseError() }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                guard digits() > 0 else { throw ParseError() }
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
                index += 1
                if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
                guard digits() > 0 else { throw ParseError() }
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count else { throw ParseError() }
            guard let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else { throw ParseError() }
            index += 4
            return value
        }

        mutating func string() throws -> String {
            index += 1
            var raw: [UInt8] = []
            while true {
                guard index < bytes.count else { throw ParseError() }
                let byte = bytes[index]
                index += 1
                switch byte {
                case UInt8(ascii: "\""):
                    guard let s = String(validating: raw, as: UTF8.self) else { throw ParseError() }
                    return s
                case UInt8(ascii: "\\"):
                    guard index < bytes.count else { throw ParseError() }
                    let escape = bytes[index]
                    index += 1
                    let simple: [UInt8: UInt8] = [0x22: 0x22, 0x5C: 0x5C, 0x2F: 0x2F, 0x62: 0x08, 0x66: 0x0C, 0x6E: 0x0A, 0x72: 0x0D, 0x74: 0x09]
                    if let mapped = simple[escape] { raw.append(mapped); continue }
                    guard escape == UInt8(ascii: "u") else { throw ParseError() }
                    var code = try hex4()
                    if (0xD800...0xDBFF).contains(code) {
                        try expect("\\u")
                        let low = try hex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw ParseError() }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw ParseError() }
                    raw.append(contentsOf: Array(String(Character(scalar)).utf8))
                case 0x00..<0x20: throw ParseError()
                default: raw.append(byte)
                }
            }
        }
    }
}
