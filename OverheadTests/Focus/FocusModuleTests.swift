import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class FakeFocusWatcher: FocusWatching {
    var files: (assertions: Data, configurations: Data)?
    private var onChange: (@MainActor () -> Void)?
    func read() -> (assertions: Data, configurations: Data)? { files }
    func start(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    func stop() { onChange = nil }
    var isWatching: Bool { onChange != nil }
    func write(_ modes: [(String, Double)]) {
        files = (FocusFixtures.assertions(modes), FocusFixtures.configurations)
        onChange?()
    }
    func fire() { onChange?() }
}

@MainActor
struct FocusModuleTests {
    private final class Log { var peeks: [PeekItem] = [] }

    private func make(startingWith modes: [(String, Double)] = []) -> (FocusModule, FakeFocusWatcher, Log) {
        let watcher = FakeFocusWatcher()
        watcher.files = (FocusFixtures.assertions(modes), FocusFixtures.configurations)
        let log = Log()
        let module = FocusModule(watcher: watcher)
        module.attach(ModuleContext(now: { 0 }, changed: {}, peek: { log.peeks.append($0) },
                                    showSection: { _ in }, holdOpen: { _, _ in }))
        module.usageChanged(true)   // the notice is on in Settings
        return (module, watcher, log)
    }

    /// Off by default: the macOS Focus pill cannot be hidden, and two notices
    /// for one switch is one too many. Off, the Focus store is not even watched.
    @Test func byDefaultNoFocusChangePeeksAndNothingIsWatched() {
        let watcher = FakeFocusWatcher()
        watcher.files = (FocusFixtures.assertions([]), FocusFixtures.configurations)
        var peeks: [PeekItem] = []
        let module = FocusModule(watcher: watcher)
        module.attach(ModuleContext(now: { 0 }, changed: {}, peek: { peeks.append($0) },
                                    showSection: { _ in }, holdOpen: { _, _ in }))
        defer { withExtendedLifetime(module) {} }
        watcher.write([("com.apple.focus.work", 1)])
        #expect(peeks.isEmpty)
        #expect(!watcher.isWatching)
    }

    @Test func turningAFocusOnPeeksItsNameSymbolAndColour() {
        let (module, watcher, log) = make()
        defer { withExtendedLifetime(module) {} }
        watcher.write([("com.apple.focus.work", 1)])
        #expect(log.peeks == [PeekItem(key: "focus", text: "Desk Hours On", symbol: "briefcase.fill", tint: .teal, notice: "focus.changed")])
    }

    @Test func turningItOffPeeksOff() {
        let (module, watcher, log) = make()
        defer { withExtendedLifetime(module) {} }
        watcher.write([("com.apple.focus.work", 1)])
        watcher.write([])
        #expect(log.peeks.map(\.text) == ["Desk Hours On", "Desk Hours Off"])
        #expect(log.peeks.last?.symbol == "briefcase.fill")
    }

    @Test func repeatedWritesWithoutAChangeDoNotPeek() {
        let (module, watcher, log) = make()
        defer { withExtendedLifetime(module) {} }
        watcher.write([("com.apple.focus.work", 1)])
        watcher.write([("com.apple.focus.work", 1)])
        watcher.write([("com.apple.focus.work", 5)])
        #expect(log.peeks.count == 1)
    }

    @Test func theStateAtStartUpIsReadSilently() {
        let (module, watcher, log) = make(startingWith: [("com.apple.focus.work", 1)])
        defer { withExtendedLifetime(module) {} }
        #expect(log.peeks.isEmpty)
        watcher.write([("com.apple.focus.work", 1)])
        #expect(log.peeks.isEmpty)
    }

    @Test func switchingFromOneFocusToAnotherPeeksTheNewOne() {
        let (module, watcher, log) = make(startingWith: [("com.apple.focus.work", 1)])
        defer { withExtendedLifetime(module) {} }
        watcher.write([("custom.one", 2)])
        #expect(log.peeks.map(\.text) == ["Painting On"])
    }

    @Test func anUnreadableStoreIsNotTakenAsOff() {
        let (module, watcher, log) = make()
        defer { withExtendedLifetime(module) {} }
        watcher.write([("com.apple.focus.work", 1)])
        watcher.files = nil
        watcher.fire()
        #expect(log.peeks.map(\.text) == ["Desk Hours On"])
    }
}
