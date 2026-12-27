import AppKit
import Observation
import SwiftUI

/// The one fixed, clear, non-activating panel across the top of the notch screen. Clear areas
/// pass clicks through; only drawn SwiftUI shapes take them.
/// It becomes key only during a keyboard session (`KeyboardSession`), so otherwise it never
/// takes keyboard focus from the frontmost app.
final class NotchPanel: NSPanel, NotchPanelHosting {
    /// False except during a keyboard session. A window without a title bar cannot become key
    /// unless this override says so (NSWindow.canBecomeKey), so false keeps the old behaviour.
    var allowsKey = false
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { allowsKey }
    var isKey: Bool { isKeyWindow }

    init(rootView: some View) {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications,
        ]
        hidesOnDeactivate = false
        // Overhead is never the active app, and tooltips are off for those by default.
        allowsToolTipsWhenApplicationIsInactive = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)

        let host = PanelHostingView(rootView: rootView)
        host.sizingOptions = []
        contentView = host
        NotificationCenter.default.addObserver(
            self, selector: #selector(didResignKey), name: NSWindow.didResignKeyNotification, object: self
        )
    }

    @objc private func didResignKey(_ note: Notification) {
        onResignKey?()
    }

    func takeKeyboard() {
        makeKey()
    }

    /// `resignKey()` is documented as not to be called directly, but on a non-activating panel
    /// nothing else drops key without another window taking it; the spike checks showed it
    /// returns the keyboard to the previous app, also over a full-screen Space.
    func giveKeyboardBack() {
        makeFirstResponder(nil)
        resignKey()
    }

    func place(frame: CGRect) {
        setFrame(frame, display: true)
    }

    func orderFront() {
        orderFrontRegardless()
    }

    func orderOut() {
        orderOut(nil)
    }
}

/// Runs shell timers on the main actor at moments of the system uptime clock.
@MainActor
final class MainActorScheduler: ShellScheduling {
    private struct Handle: ShellCancellable {
        let task: Task<Void, Never>
        func cancel() { task.cancel() }
    }

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func schedule(at deadline: TimeInterval, _ action: @escaping () -> Void) -> ShellCancellable {
        let delay = max(0, deadline - Self.now())
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return Handle(task: task)
    }
}

/// Builds the shell from real screens, the real pointer and the run loop, and follows screen
/// changes (displays plugged, lid closed, resolution changed).
@MainActor
final class ShellRuntime {
    /// One shell per process, however often SwiftUI re-creates the App value.
    static let shared = ShellRuntime()

    private(set) var controller: PanelController!
    private(set) var placeholders: Placeholders!
    /// The global shortcuts; hosted tests register nothing with the system.
    private(set) var shortcuts: GlobalShortcuts!
    /// Built before any module attaches. Hosted tests keep theirs in memory.
    let settings = SettingsStore(backend: ShellRuntime.isRunningTests ? InMemorySettingsBackend() : UserDefaults.standard)
    /// Nil in hosted tests.
    private(set) var updater: Updater?
    /// Nil in hosted tests.
    private(set) var keepAwake: KeepAwake?
    private var observer: NSObjectProtocol?
    private var videoWatcher: FullScreenVideoWatcher?
    private var spaceObserver: NSObjectProtocol?

    private init() {
        controller = PanelController(
            panelHeight: ShellLook.panelHeight,
            screens: { NSScreen.screens.map(ScreenSnapshot.init) },
            clock: MainActorScheduler.now,
            mouseLocation: { NSEvent.mouseLocation },
            scheduler: MainActorScheduler(),
            makePanel: { [unowned self] in NotchPanel(rootView: NotchRootView(controller: self.controller)) }
        )
        // Hosted tests launch the app: real modules (helper processes, sockets, global event
        // monitors) stay out of it; tests build the modules they need themselves.
        let modules = Self.isRunningTests ? [] : ModuleRegistry.all()
        // The Pocket's Convert picker opens the panel on the Shelf, also with no notch screen.
        for case let shelf as ShelfModule in modules {
            shelf.opensConvertPicker = { [weak self] held in self?.controller.holdOpenAnywhere(held, showing: .shelf) }
        }
        placeholders = Placeholders(
            controller: controller,
            clock: MainActorScheduler.now,
            modules: modules,
            settings: settings
        )
        let settings = settings
        shortcuts = GlobalShortcuts(
            store: settings,
            registrar: Self.isRunningTests ? InertHotkeyRegistrar() : CarbonHotkeyRegistrar(),
            system: SymbolicHotKeys(),
            tabs: { [unowned self] in self.controller.sections.map(\.id).filter { !settings.isTabHidden($0) } },
            perform: { [unowned self] in self.controller.shortcutPressed($0) }
        )
        if !Self.isRunningTests {
            updater = Updater.live(settings: settings, backend: UserDefaults.standard, modules: modules) { [weak self] in self?.keepAwake }
            controller.updater = updater
            let agents = modules.lazy.compactMap { $0 as? AgentsModule }.first
            keepAwake = KeepAwake.live(agents: agents, settings: settings)
            controller.keepAwake = keepAwake
            keepAwake?.start()
        }
        followSections()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !Self.isRunningTests else { return }
                self?.controller.screensChanged()
                self?.videoWatcher?.check()
            }
        }
        // Not during the App scene's own update: SwiftUI forbids building windows from there.
        Task { @MainActor [weak self] in
            guard !Self.isRunningTests else { return }
            self?.controller.screensChanged()
            self?.watchFullScreenVideo()
        }
    }

    private func watchFullScreenVideo() {
        let reader = SystemFullScreenReader()
        let watcher = FullScreenVideoWatcher(
            space: reader.space, holders: reader.holders, windowOwners: reader.windowOwners,
            clock: MainActorScheduler.now, scheduler: MainActorScheduler()
        ) { [weak self] in self?.controller.setVideoPlaying($0) }
        videoWatcher = watcher
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak watcher] _ in
            MainActor.assumeIsolated { watcher?.check() }
        }
        watcher.check()
    }

    /// Registers the shortcuts for the pill's tabs now, and again whenever they change.
    private func followSections() {
        withObservationTracking {
            shortcuts.refresh()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSections() }
        }
    }

    /// Hosted tests launch the app; keep the real panel off the screen while they run.
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

/// The panel's SwiftUI host. The panel is never the active window, so every click on it is a
/// first click, which AppKit passes on only to views that accept it (NSView.acceptsFirstMouse
/// is false by default). SwiftUI's own controls take it anyway, but on macOS 26 its gestures
/// do not: the pill's tabs (a press gesture, for click, long press and drag) stayed dead there.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
