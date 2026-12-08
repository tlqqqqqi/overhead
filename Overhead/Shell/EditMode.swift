import AppKit
import CoreGraphics

/// Which + list is open in edit mode: hidden tabs (the pill's +) or hidden Home widgets.
enum EditChooser: Equatable {
    case tabs
    case widgets
}

/// Parts of the edit footprint the view measures (panel coordinates); they count as inside
/// for clicks and keep-open.
enum EditPart: Hashable {
    case done
    case tabPlus
    case widgetPlus
    case chooser
}

/// A row in a + list, or a widget on Home in edit mode.
struct EditChoice: Equatable, Identifiable {
    var id: String
    var title: String
    var symbol: String
    /// For a hidden Home widget: whether it would fit on Home if added now (the Home width
    /// rule). A tab always fits.
    var fits: Bool = true
}

/// An empty place in Home's row while editing, left by the removed widget `widgetID`.
/// `position` is its place in the row of widgets and slots (`HomeLayout.row`). Slots vanish
/// when editing ends.
struct HomeSlot: Hashable {
    var position: Int
    var widgetID: String
}

/// A change made in edit mode; the host writes it to Settings.
enum EditChange: Equatable {
    /// The shown tabs in their new order, Home left out.
    case tabOrder([SectionID])
    case tabHidden(SectionID, Bool)
    /// Home's shown widgets in their new order.
    case homeOrder([String])
    /// The (x) on a Home widget: it hides, and so does every configured widget not in
    /// `keeping` (Home's widgets as shown now, the removed one left out), so the freed width
    /// never pulls in a widget that had no room.
    case widgetRemoved(String, keeping: [String])
    /// A widget picked from an empty slot: it lands at `index` among `shown` (Home's widgets as
    /// shown now).
    case widgetInserted(String, at: Int, shown: [String])
    /// A widget added from the + list: back in its old place if that place shows, otherwise
    /// right after `shown` (Home's widgets as shown now), so an add never lands out of sight.
    case widgetAdded(String, after: [String])
}

/// The event paths that end edit mode while the panel is key: Esc, a click, the app resigning.
@MainActor
protocol EditEventMonitoring: AnyObject {
    /// `mouseDown` gets the click's global AppKit location.
    func start(escape: @escaping () -> Void, mouseDown: @escaping (CGPoint) -> Void, appResigned: @escaping () -> Void)
    func stop()
}

/// Local NSEvent monitors (only events sent to Overhead's own windows; no Accessibility, no
/// global tap) and the app's resign notification, while edit mode runs.
@MainActor
final class AppEditMonitor: EditEventMonitoring {
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?
    private var onResign: (() -> Void)?
    /// The Escape key's virtual key code.
    private static let escapeKeyCode: UInt16 = 53

    func start(escape: @escaping () -> Void, mouseDown: @escaping (CGPoint) -> Void, appResigned: @escaping () -> Void) {
        stop()
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            guard event.keyCode == Self.escapeKeyCode else { return event }
            MainActor.assumeIsolated { escape() }
            return nil
        }) {
            monitors.append(keys)
        }
        if let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { event in
            MainActor.assumeIsolated { mouseDown(NSEvent.mouseLocation) }
            return event
        }) {
            monitors.append(clicks)
        }
        onResign = appResigned
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onResign?() }
        }
    }

    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        onResign = nil
    }
}
