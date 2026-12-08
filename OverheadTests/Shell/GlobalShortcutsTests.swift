import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Overhead

/// Records registrations as Carbon would take them; combos in `taken` fail as if another app
/// held them exclusively.
@MainActor
final class HotkeyRegistrarSpy: HotkeyRegistering {
    var onPress: ((UInt32) -> Void)?
    var taken: Set<KeyCombo> = []
    private(set) var registered: [UInt32: KeyCombo] = [:]
    private(set) var registerCalls = 0

    func register(_ combo: KeyCombo, id: UInt32) -> Bool {
        registerCalls += 1
        guard !taken.contains(combo) else { return false }
        registered[id] = combo
        return true
    }

    func unregister(id: UInt32) { registered[id] = nil }

    /// The user presses `combo` anywhere.
    func press(_ combo: KeyCombo) {
        guard let id = registered.first(where: { $0.value == combo })?.key else { return }
        onPress?(id)
    }
}

final class SystemShortcutsFake: SystemShortcutChecking {
    var taken: Set<KeyCombo> = []
    func isTaken(_ combo: KeyCombo) -> Bool { taken.contains(combo) }
}

private let cmdK = KeyCombo(keyCode: 40, modifiers: [.command, .option], key: "K")
private let ctrlM = KeyCombo(keyCode: 46, modifiers: .control, key: "M")

@MainActor
private final class ShortcutsFixture {
    let store = SettingsStore(backend: InMemorySettingsBackend())
    let registrar = HotkeyRegistrarSpy()
    let system = SystemShortcutsFake()
    var tabs: [SectionID] = [.home, .music, .calendar]
    var performed: [ShortcutAction] = []
    lazy var shortcuts = GlobalShortcuts(
        store: store, registrar: registrar, system: system,
        tabs: { [unowned self] in self.tabs },
        perform: { [unowned self] in self.performed.append($0) }
    )
}

@MainActor
struct GlobalShortcutsTests {
    @Test func theToggleDefaultsToOptionSpaceAndTabsToNothing() {
        let f = ShortcutsFixture()
        f.shortcuts.refresh()
        #expect(f.shortcuts.combo(for: .toggle) == .optionSpace)
        #expect(f.shortcuts.combo(for: .tab(.music)) == nil)
        #expect(Array(f.registrar.registered.values) == [.optionSpace])
        #expect(f.shortcuts.status(for: .toggle) == .active)
        #expect(f.shortcuts.status(for: .tab(.music)) == .off)
    }

    @Test func aPressRunsItsAction() {
        let f = ShortcutsFixture()
        f.shortcuts.set(cmdK, for: .tab(.calendar))
        f.registrar.press(.optionSpace)
        f.registrar.press(cmdK)
        #expect(f.performed == [.toggle, .tab(.calendar)])
    }

    @Test func aClearedToggleStaysClearedAcrossLaunches() {
        let f = ShortcutsFixture()
        f.shortcuts.set(nil, for: .toggle)
        #expect(f.shortcuts.combo(for: .toggle) == nil)
        #expect(f.registrar.registered.isEmpty)
        let again = GlobalShortcuts(store: f.store, registrar: HotkeyRegistrarSpy(), system: f.system,
                                    tabs: { [] }, perform: { _ in })
        #expect(again.combo(for: .toggle) == nil)
    }

    @Test func aChangedComboReplacesTheOldRegistration() {
        let f = ShortcutsFixture()
        f.shortcuts.refresh()
        f.shortcuts.set(ctrlM, for: .toggle)
        #expect(Array(f.registrar.registered.values) == [ctrlM])
        f.registrar.press(.optionSpace)
        #expect(f.performed.isEmpty)
    }

    @Test func aComboMacOSUsesIsReportedAndNotRegistered() {
        let f = ShortcutsFixture()
        f.system.taken = [cmdK]
        f.shortcuts.set(cmdK, for: .tab(.music))
        #expect(f.shortcuts.status(for: .tab(.music)) == .usedByMacOS)
        #expect(!f.registrar.registered.values.contains(cmdK))
    }

    @Test func aFailedRegistrationIsReported() {
        let f = ShortcutsFixture()
        f.registrar.taken = [.optionSpace]
        f.shortcuts.refresh()
        #expect(f.shortcuts.status(for: .toggle) == .takenByAnotherApp)
    }

    @Test func theSameComboTwiceGoesToTheFirstOnly() {
        let f = ShortcutsFixture()
        f.shortcuts.set(.optionSpace, for: .tab(.music))
        #expect(f.shortcuts.status(for: .toggle) == .active)
        #expect(f.shortcuts.status(for: .tab(.music)) == .duplicate(of: .toggle))
        f.registrar.press(.optionSpace)
        #expect(f.performed == [.toggle])
    }

    @Test func aHiddenTabsShortcutIsKeptButNotRegistered() {
        let f = ShortcutsFixture()
        f.shortcuts.set(cmdK, for: .tab(.music))
        f.tabs = [.home, .calendar]
        f.shortcuts.refresh()
        #expect(!f.registrar.registered.values.contains(cmdK))
        #expect(f.shortcuts.combo(for: .tab(.music)) == cmdK)
        #expect(f.shortcuts.actions == [.toggle, .tab(.home), .tab(.calendar)])
        f.tabs = [.home, .music, .calendar]
        f.shortcuts.refresh()
        #expect(f.registrar.registered.values.contains(cmdK))
    }

    @Test func suspendingForRecordingUnregistersEverythingUntilResumed() {
        let f = ShortcutsFixture()
        f.shortcuts.refresh()
        f.shortcuts.suspend()
        #expect(f.registrar.registered.isEmpty)
        f.shortcuts.set(ctrlM, for: .tab(.home))
        #expect(f.registrar.registered.isEmpty)
        f.shortcuts.resume()
        #expect(Set(f.registrar.registered.values) == [.optionSpace, ctrlM])
    }

    @Test func anUnchangedRefreshDoesNotReregister() {
        let f = ShortcutsFixture()
        f.shortcuts.refresh()
        let calls = f.registrar.registerCalls
        f.shortcuts.refresh()
        #expect(f.registrar.registerCalls == calls)
    }

    @Test func aSettingsChangeElsewhereRefreshes() {
        let f = ShortcutsFixture()
        f.shortcuts.refresh()
        f.store.set(GlobalShortcuts.key(for: .tab(.music)), .string(cmdK.stored))
        #expect(f.registrar.registered.values.contains(cmdK))
    }
}

struct KeyComboTests {
    @Test func storedFormRoundTrips() {
        #expect(KeyCombo(stored: cmdK.stored) == cmdK)
        #expect(KeyCombo(stored: "") == nil)
        #expect(KeyCombo(stored: "garbage") == nil)
    }

    @Test func keyCapsFollowMacOSModifierOrder() {
        let combo = KeyCombo(keyCode: 40, modifiers: [.command, .shift, .option, .control], key: "K")
        #expect(combo.caps == ["\u{2303}", "\u{2325}", "\u{21E7}", "\u{2318}", "K"])
        #expect(KeyCombo.optionSpace.caps == ["\u{2325}", "Space"])
    }

    @Test func carbonModifiersUseCarbonsMasks() {
        #expect(KeyCombo.optionSpace.carbonModifiers == UInt32(optionKey))
        #expect(cmdK.carbonModifiers == UInt32(cmdKey | optionKey))
    }
}

struct ShortcutRecordingTests {
    @Test func escapeCancelsAndDeleteClears() {
        #expect(ShortcutRecording.outcome(keyCode: 53, flags: [], characters: "\u{1B}") == .cancel)
        #expect(ShortcutRecording.outcome(keyCode: 51, flags: [], characters: "\u{7F}") == .clear)
    }

    @Test func aKeyWithCommandOptionOrControlIsTaken() {
        #expect(ShortcutRecording.outcome(keyCode: 49, flags: [.option], characters: " ")
            == .set(.optionSpace))
        #expect(ShortcutRecording.outcome(keyCode: 40, flags: [.command, .option], characters: "k")
            == .set(cmdK))
    }

    @Test func aPlainOrShiftOnlyKeyNeedsAModifier() {
        #expect(ShortcutRecording.outcome(keyCode: 40, flags: [], characters: "k") == .needsModifier)
        #expect(ShortcutRecording.outcome(keyCode: 40, flags: [.shift], characters: "K") == .needsModifier)
    }

    @Test func aFunctionKeyAloneIsTaken() {
        #expect(ShortcutRecording.outcome(keyCode: 96, flags: [.function], characters: "")
            == .set(KeyCombo(keyCode: 96, modifiers: [], key: "F5")))
    }
}
