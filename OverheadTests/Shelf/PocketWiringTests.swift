import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// Records where the pocket was shown and how often it was hidden.
@MainActor
final class FakePocketPresenter: PocketPresenting {
    private(set) var shown: [CGPoint] = []
    private(set) var hides = 0

    func show(under point: CGPoint) { shown.append(point) }
    func hide() { hides += 1 }
}

/// What the real `SystemDragWatcher` polls, faked: button, pointer, drag pasteboard count, clock.
/// The pointer lives far from any real notch so the notch path never matches the real screens.
@MainActor
final class PocketPollWorld {
    static let far: CGFloat = -50_000
    var buttonDown = false
    var location = CGPoint(x: far + 500, y: far + 400)
    var dragCount = 7
    var time: TimeInterval = 100
    var carriesFileURLs = true

    lazy var watcher = SystemDragWatcher(probe: DragProbe(
        sample: { [unowned self] in
            DragSample(buttonDown: self.buttonDown, location: self.location, dragCount: self.dragCount)
        },
        carriesFiles: { true },
        carriesFileURLs: { [unowned self] in self.carriesFileURLs },
        now: { [unowned self] in self.time }
    ))

    /// Press, then the dragging app begins a drag session.
    func pressAndDrag() {
        buttonDown = true
        watcher.poll()
        dragCount += 1
        watcher.poll()
    }

    func release() {
        buttonDown = false
        watcher.poll()
    }

    /// Sideways legs of 80 pt every 0.1 s around `x` (relative to `far`), one poll per frame.
    func shake(legs: Int = 6, aroundX x: CGFloat = 500, y: CGFloat = 400) {
        let start = time
        var points: [(TimeInterval, CGFloat)] = []
        for leg in 0...legs { points.append((Double(leg) * 0.1, leg.isMultiple(of: 2) ? x : x + 80)) }
        var t = 0.0
        while t <= points.last!.0 + 1e-9 {
            let next = points.firstIndex { $0.0 >= t - 1e-9 } ?? points.count - 1
            let b = points[next], a = next == 0 ? b : points[next - 1]
            let f = b.0 == a.0 ? 1 : (t - a.0) / (b.0 - a.0)
            time = start + t
            location = CGPoint(x: Self.far + a.1 + (b.1 - a.1) * f, y: Self.far + y)
            watcher.poll()
            t += 1.0 / 60
        }
        time += 1.0 / 60
    }
}

/// The pocket wired to the drag watcher, the Shelf and the `shelf.pocket` setting.
@MainActor
struct PocketWiringTests {
    private let temp: TempDir
    private let shell = ContextRecorder()
    private let presenter = FakePocketPresenter()
    private let world = PocketPollWorld()

    init() throws {
        temp = try TempDir()
    }

    private func makeModule(drags: any DragWatching, shakes: (any ShakeWatching)?, context: ModuleContext? = nil) -> ShelfModule {
        let clock = StoreClock()
        let presenter = presenter
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)"),
                              now: { clock.now }, bootTime: { clock.bootTime }),
            drags: drags, sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: temp.url.appendingPathComponent("Downloads", isDirectory: true), links: FakeLinks(),
            opener: FakeOpener(),
            convert: ConvertSetup(
                catalogue: ConvertCatalogue(),
                backends: ConversionBackends(
                    image: FakeImageConverter(), pdf: FakePDFTool(), media: FakeMediaConverter(),
                    archive: FakeArchiver(), office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            ),
            shakes: shakes,
            makePocketPresenter: { _ in presenter }
        )
        module.attach(context ?? shell.context)
        module.usageChanged(true)
        return module
    }

    /// The real watcher, polled by hand, as both the notch's drags and the pocket's shakes.
    private func realModule() -> ShelfModule {
        makeModule(drags: world.watcher, shakes: world.watcher)
    }

    private func file(_ name: String = "photo.png") throws -> URL {
        try temp.file(name, in: "Pictures")
    }

    private func global(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: PocketPollWorld.far + x, y: PocketPollWorld.far + y)
    }

    // MARK: - The setting

    @Test func theSettingIsOnByDefaultAndRoundTripsThroughTheDocument() throws {
        let backend = InMemorySettingsBackend()
        let first = SettingsRecorder(backend: backend)
        let module = makeModule(drags: FakeDragWatcher(), shakes: nil, context: first.context)
        #expect(module.pocketOn)
        #expect(first.settings.bool(ShelfModule.pocketKey) == nil)

        module.pocketOn = false
        #expect(first.settings.bool(ShelfModule.pocketKey) == false)

        let reread = SettingsStore(backend: backend)
        #expect(reread.bool(ShelfModule.pocketKey) == false)
        let data = try JSONEncoder().encode(reread.document)
        let decoded = try JSONDecoder().decode(SettingsDocument.self, from: data)
        #expect(decoded.values[ShelfModule.pocketKey] == .bool(false))
    }

    @Test func theSwitchFollowsTheSettingIntoTheWatcher() {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        #expect(drags.pocketEnabled)
        module.pocketOn = false
        #expect(!drags.pocketEnabled)
        module.pocketOn = true
        #expect(drags.pocketEnabled)
    }

    // MARK: - Watcher running

    @Test func theWatcherKeepsRunningWhileNotInUseWithThePocketOnAndStopsWhenBothAreOff() {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        module.usageChanged(false)
        #expect(drags.isRunning)
        #expect(drags.pocketEnabled)

        module.pocketOn = false
        #expect(!drags.isRunning)

        module.pocketOn = true
        #expect(drags.isRunning)
        module.usageChanged(true)
        module.pocketOn = false
        #expect(drags.isRunning, "in use still watches for the notch")
    }

    @Test func notInUseTheNotchPathStaysOffWhileThePocketWatches() {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        module.usageChanged(false)
        drags.send(.started)
        #expect(!module.isDragActive)
        #expect(shell.holds.isEmpty)
        drags.send(.ended)
        #expect(shell.holds.isEmpty)
    }

    // MARK: - Shakes

    @Test func aShakeOpensThePocketUnderThePointer() throws {
        let module = realModule()
        world.watcher.start()
        defer { world.watcher.stop() }
        world.pressAndDrag()
        world.shake()
        let pocket = try #require(module.pocket)
        #expect(pocket.model.isOpen)
        #expect(presenter.shown.count == 1)
        let point = presenter.shown.first ?? .zero
        #expect(abs(point.y - (PocketPollWorld.far + 400)) < 0.001)
    }

    @Test func aLaterDragShakeMovesTheOpenPocketAndExpandsACollapsedOne() throws {
        let module = realModule()
        world.watcher.start()
        defer { world.watcher.stop() }
        world.pressAndDrag()
        world.shake()
        world.release()
        let model = try #require(module.pocket?.model)
        model.add([try file()])
        model.collapse()

        world.pressAndDrag()
        world.shake(aroundX: 900, y: 200)
        #expect(presenter.shown.count == 2)
        #expect(abs((presenter.shown.last?.y ?? 0) - (PocketPollWorld.far + 200)) < 0.001)
        #expect(!model.isCollapsed)
        #expect(model.isOpen)
        #expect(model.entries.count == 1, "the same pocket, not a second one")
        #expect(presenter.hides == 0)
    }

    @Test func aDragOutOfThePocketDoesNotShakeItOpenAgain() throws {
        let module = realModule()
        world.watcher.start()
        defer { world.watcher.stop() }
        let model = try #require(module.pocket?.model)
        model.open()
        model.add([try file()])
        _ = model.beginDragOut(entry: nil)

        world.pressAndDrag()
        world.shake()
        #expect(presenter.shown.isEmpty)
    }

    @Test func switchingOffMidDragStopsTheFastPollAndTheShake() {
        let module = realModule()
        world.watcher.start()
        defer { world.watcher.stop() }
        world.pressAndDrag()
        #expect(world.watcher.pollInterval == SystemDragWatcher.fastInterval)

        module.pocketOn = false
        #expect(world.watcher.pollInterval == SystemDragWatcher.interval)
        world.shake()
        #expect(presenter.shown.isEmpty)
        #expect(world.watcher.pollInterval == SystemDragWatcher.interval)
    }

    @Test func switchingOnMidPressReplaysNoStaleSamples() {
        let module = realModule()
        module.pocketOn = false
        world.watcher.start()
        defer { world.watcher.stop() }
        world.pressAndDrag()
        // Five legs while off, then one more after switching on: only one leg counts.
        world.shake(legs: 5)
        module.pocketOn = true
        world.shake(legs: 1, aroundX: 500)
        #expect(presenter.shown.isEmpty)

        // A whole shake after switching on opens it.
        world.shake()
        #expect(presenter.shown.count == 1)
    }

    @Test func anOpenPocketStaysUsableWhenSwitchedOff() throws {
        let module = realModule()
        world.watcher.start()
        defer { world.watcher.stop() }
        world.pressAndDrag()
        world.shake()
        world.release()
        let model = try #require(module.pocket?.model)

        module.pocketOn = false
        #expect(model.isOpen)
        #expect(presenter.hides == 0)
        #expect(model.add([try file()]))
        #expect(model.entries.count == 1)

        model.discard()
        #expect(presenter.hides == 1)
    }

    // MARK: - The notch path is unchanged

    @Test(arguments: [true, false])
    func notchDragsAndLinkDropsAreUnchanged(pocketOn: Bool) async throws {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        module.pocketOn = pocketOn
        #expect(drags.isRunning)

        drags.send(.started)
        #expect(shell.holds == [.init(held: true, section: .shelf)])
        #expect(module.isDragActive)
        #expect(module.dropOnShelf([URL(string: "https://youtu.be/Xy12AbCd-34")!]))
        drags.send(.ended)
        await module.settle()
        #expect(shell.holds == [.init(held: true, section: .shelf), .init(held: false, section: nil)])
        #expect(module.downloads.cards.first?.phase == .choosing)
    }

    // MARK: - Convert picker

    @Test func convertOnHeldFilesHoldsThePanelOnThePickerThroughADragEnd() throws {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        let model = try #require(module.pocket?.model)
        model.open()
        model.add([try file()])

        #expect(model.convert())
        #expect(module.screen == .convertPicker)
        #expect(shell.holds == [.init(held: true, section: .shelf)])

        // A notch drag starting and ending meanwhile leaves the picker held.
        drags.send(.started)
        drags.send(.ended)
        #expect(shell.isHeld)
        // Visible, then the pointer leaves: still held until a choice or Cancel.
        module.visibilityChanged(.full)
        #expect(module.pendingConvert != nil)

        module.cancelPendingConvert()
        #expect(!shell.isHeld)
        #expect(module.pendingConvert == nil)
    }

    @Test func aChoiceInThePickerLetsThePanelGo() throws {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        let model = try #require(module.pocket?.model)
        model.open()
        model.add([try file()])
        #expect(model.convert())
        let action = try #require(module.pendingConvertActions.first)
        module.choosePendingConvert(action)
        #expect(!shell.isHeld)
    }

    @Test func theShellPathIsUsedWhenTheAppSetsIt() throws {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        var calls: [Bool] = []
        module.opensConvertPicker = { calls.append($0) }
        let model = try #require(module.pocket?.model)
        model.open()
        model.add([try file()])
        #expect(model.convert())
        #expect(calls == [true])
        #expect(shell.holds.isEmpty)
        module.cancelPendingConvert()
        #expect(calls == [true, false])
    }

    @Test func aPhysicalDropOnThePocketsConvertTileHoldsThePicker() throws {
        let drags = FakeDragWatcher()
        let module = makeModule(drags: drags, shakes: drags)
        let model = try #require(module.pocket?.model)
        model.open()
        drags.dragSession += 1
        #expect(model.dropOnTile([try file()], tile: .convert))
        #expect(module.screen == .convertPicker)
        #expect(shell.isHeld)
    }
}
