import Foundation

/// Reads one group of system figures. Every group has a live reader (system calls) and a fake
/// for tests. A reader that throws marks only its own group unavailable, so a broken source
/// hides one tile and nothing else.
protocol MetricReader<Value>: Sendable {
    associatedtype Value: Sendable
    func read() throws -> Value
}

/// Why a reader could not deliver. The text goes into the log, never
/// into a tile (an unavailable tile is hidden).
struct ReaderUnavailable: Error, Equatable, CustomStringConvertible {
    var reason: String
    init(_ reason: String) { self.reason = reason }
    var description: String { reason }
}

/// A reader that returns whatever its closure gives: the fake in tests, and the adapter for
/// the live readers.
struct ClosureReader<Value: Sendable>: MetricReader {
    private let body: @Sendable () throws -> Value
    init(_ body: @escaping @Sendable () throws -> Value) { self.body = body }
    func read() throws -> Value { try body() }
}
