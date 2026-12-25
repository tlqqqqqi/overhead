import AppKit
import IOKit.pwr_mgt

/// What may still peek over a full-screen video (Settings, Notch & Notices).
enum VideoNotices: String, CaseIterable {
    /// An agent's approval request, a dropped connection, a meeting soon or starting.
    case urgent
    case approvals
    case nothing

    var title: String {
        switch self {
        case .urgent: "Urgent alerts"
        case .approvals: "Only agent approvals"
        case .nothing: "Nothing"
        }
    }

    private static let approvalNotices: Set<String> = ["agents.approval"]
    private static let urgentNotices = approvalNotices.union([
        "vpn.dropped.peek", "calendar.meetingSoon", "calendar.meetingNow",
    ])

    /// Whether a peek of this notice may show; one without a notice may not.
    func allows(_ notice: String?) -> Bool {
        guard let notice else { return false }
        return switch self {
        case .urgent: Self.urgentNotices.contains(notice)
        case .approvals: Self.approvalNotices.contains(notice)
        case .nothing: false
        }
    }
}

/// The Space a display shows now.
struct DisplaySpace: Equatable {
    var id: UInt64
    var isFullScreen: Bool
}

/// A process that keeps the display awake, as video players do while they play.
struct DisplayAwakeHolder: Equatable {
    /// The process, the one it acts for, and the app responsible for it (a browser's helper).
    var pids: Set<pid_t>
    var processName: String
}

/// Tells when the notch screen shows a full-screen video: its Space is a full-screen one, and an
/// app with a window there keeps the display awake. A Space seen playing stays a video Space
/// while it is shown, so a pause changes nothing, and again when the user swipes back to it.
@MainActor
final class FullScreenVideoWatcher {
    /// Seconds between looks while a full-screen Space without a video shows; a Space change
    /// is checked at once, and nothing runs otherwise.
    static let interval: TimeInterval = 2
    /// Keeps the display awake on request, not for a video.
    private static let notPlayers: Set<String> = ["caffeinate"]

    private let space: () -> DisplaySpace?
    private let holders: () -> [DisplayAwakeHolder]
    private let windowOwners: () -> Set<pid_t>
    private let clock: () -> TimeInterval
    private let scheduler: ShellScheduling
    private let onChange: (Bool) -> Void
    private var videoSpaces: Set<UInt64> = []
    private var isPlaying = false
    private var timer: ShellCancellable?

    init(
        space: @escaping () -> DisplaySpace?,
        holders: @escaping () -> [DisplayAwakeHolder],
        windowOwners: @escaping () -> Set<pid_t>,
        clock: @escaping () -> TimeInterval,
        scheduler: ShellScheduling,
        onChange: @escaping (Bool) -> Void
    ) {
        self.space = space
        self.holders = holders
        self.windowOwners = windowOwners
        self.clock = clock
        self.scheduler = scheduler
        self.onChange = onChange
    }

    /// Looks now: at launch, on a Space change and on a screen change.
    func check() {
        timer?.cancel()
        timer = nil
        guard let space = space(), space.isFullScreen else {
            report(false)
            return
        }
        if !videoSpaces.contains(space.id), playsVideo() { videoSpaces.insert(space.id) }
        let playing = videoSpaces.contains(space.id)
        report(playing)
        guard !playing else { return }
        timer = scheduler.schedule(at: clock() + Self.interval) { [weak self] in self?.check() }
    }

    private func playsVideo() -> Bool {
        let players = holders().filter { !Self.notPlayers.contains($0.processName) }
        guard !players.isEmpty else { return false }
        let owners = windowOwners()
        return players.contains { !$0.pids.isDisjoint(with: owners) }
    }

    private func report(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        onChange(playing)
    }
}

/// Reads the real Mac for `FullScreenVideoWatcher`. Nothing here needs a permission.
@MainActor
final class SystemFullScreenReader {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t

    /// The type WindowServer gives a full-screen (or split view) Space.
    private static let fullScreenType = 4

    private let mainConnection: MainConnection?
    private let copySpaces: CopySpaces?
    private let responsiblePID: ResponsiblePID?

    /// Private WindowServer calls, looked up by name: missing on a later macOS, no Space ever
    /// reads as full screen and the notch behaves as without this feature.
    init() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let find = { (name: String) in skyLight.flatMap { dlsym($0, name) } }
        mainConnection = find("SLSMainConnectionID").map { unsafeBitCast($0, to: MainConnection.self) }
        copySpaces = find("SLSCopyManagedDisplaySpaces").map { unsafeBitCast($0, to: CopySpaces.self) }
        responsiblePID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
            .map { unsafeBitCast($0, to: ResponsiblePID.self) }
    }

    /// The Space the notch screen shows; nil with no notch screen.
    func space() -> DisplaySpace? {
        guard let display = Self.notchDisplay(), let mainConnection, let copySpaces,
              let displays = copySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        return Self.space(in: displays, displayUUID: Self.uuid(of: display))
    }

    /// The display's own entry, or the only one ("Main") when displays share their Spaces.
    static func space(in displays: [[String: Any]], displayUUID: String?) -> DisplaySpace? {
        let entry = displays.first { $0["Display Identifier"] as? String == displayUUID }
            ?? displays.first { $0["Display Identifier"] as? String == "Main" }
        guard let current = entry?["Current Space"] as? [String: Any],
              let id = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value
        else { return nil }
        return DisplaySpace(id: id, isFullScreen: (current["type"] as? NSNumber)?.intValue == fullScreenType)
    }

    func holders() -> [DisplayAwakeHolder] {
        var copied: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&copied) == kIOReturnSuccess,
              let byProcess = copied?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return [] }
        return byProcess.flatMap { pid, assertions in
            assertions.filter(Self.keepsDisplayAwake).map { assertion in
                let holder = pid.int32Value
                let actsFor = (assertion["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value
                let apps = [holder, actsFor].compactMap { $0 }.compactMap { responsiblePID?($0) }
                return DisplayAwakeHolder(
                    pids: Set(([holder, actsFor].compactMap { $0 } + apps).filter { $0 > 0 }),
                    processName: assertion["Process Name"] as? String ?? ""
                )
            }
        }
    }

    static func keepsDisplayAwake(_ assertion: [String: Any]) -> Bool {
        let types = [kIOPMAssertPreventUserIdleDisplaySleep as String, kIOPMAssertionTypeNoDisplaySleep as String]
        guard let type = assertion[kIOPMAssertionTypeKey as String] as? String, types.contains(type) else { return false }
        return (assertion[kIOPMAssertionLevelKey as String] as? NSNumber)?.intValue != 0
    }

    /// The apps with an ordinary window on the notch screen's current Space, and the browser
    /// behind each web app among them.
    func windowOwners() -> Set<pid_t> {
        guard let display = Self.notchDisplay(),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }
        let screen = CGDisplayBounds(display)
        let owners = Set(windows.compactMap { window -> pid_t? in
            guard (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.intersects(screen)
            else { return nil }
            return (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        })
        return Self.withBrowsers(owners, browserOf: Self.browserBundleID, running: { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
        })
    }

    /// A Chromium web app owns its window, but its browser plays the video and holds the
    /// display assertion.
    static func withBrowsers(
        _ owners: Set<pid_t>, browserOf: (pid_t) -> String?, running: (String) -> [pid_t]
    ) -> Set<pid_t> {
        owners.union(owners.compactMap(browserOf).flatMap(running))
    }

    /// The browser a web app names in its Info.plist; nil for any other app.
    private static func browserBundleID(of app: pid_t) -> String? {
        guard let url = NSRunningApplication(processIdentifier: app)?.bundleURL else { return nil }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CrBundleIdentifier") as? String
    }

    private static func notchDisplay() -> CGDirectDisplayID? {
        let screen = NSScreen.screens.first { NotchGeometry.notchRect(on: ScreenSnapshot($0)) != nil }
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value
    }

    private static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
