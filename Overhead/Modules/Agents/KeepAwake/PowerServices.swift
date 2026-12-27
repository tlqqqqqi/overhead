import AppKit
import IOKit
import IOKit.pwr_mgt

/// The kernel's switch for sleep on a closed lid. It needs no root, is lost at a restart and
/// stays set when the process that set it dies: see `LidWatchdog`.
struct LidSwitch: Sendable {
    private let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))

    var isConnected: Bool { connection != 0 }

    /// On: the lid no longer puts the Mac to sleep. False when the kernel refused.
    func set(_ on: Bool) -> Bool {
        guard connection != 0 else { return false }
        var input: [UInt64] = [on ? 1 : 0]
        return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &input, 1, nil, nil) == KERN_SUCCESS
    }
}

enum PowerClock {
    /// Seconds since the start, sleep left out.
    static func awake() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    /// Seconds slept since the start.
    static func asleep() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 - awake()
    }
}

/// The assertion against idle sleep. It ends with the process, and by itself when Overhead hangs
/// and stops renewing it.
@MainActor
final class IdleSleepAssertion {
    private static let timeout: TimeInterval = 60
    private var id: IOPMAssertionID?

    /// Makes it, or starts its time anew. False when macOS refused.
    func hold() -> Bool {
        if let id, IOPMAssertionSetProperty(id, kIOPMAssertionTimeoutKey as CFString, Self.timeout as CFNumber) == kIOReturnSuccess {
            return true
        }
        release()
        var made = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithDescription(
            kIOPMAssertPreventUserIdleSystemSleep as CFString, "Overhead keeps the Mac awake" as CFString,
            nil, nil, nil, Self.timeout, kIOPMAssertionTimeoutActionRelease as CFString, &made)
        guard result == kIOReturnSuccess else { return false }
        id = made
        return true
    }

    func release() {
        if let id { IOPMAssertionRelease(id) }
        id = nil
    }
}

extension SleepHolder.Services {
    /// This Mac.
    @MainActor static func live(marker: LidMarker) -> Self {
        let assertion = IdleSleepAssertion()
        var lidSwitch = LidSwitch()
        let isRecovered = marker.recover { lidSwitch.set($0) }
        var watchdog: WatchdogProcess?
        return Self(
            holdIdleSleep: { assertion.hold() },
            renewIdleSleep: { assertion.hold() },
            releaseIdleSleep: { assertion.release() },
            setLidSwitch: {
                if !lidSwitch.isConnected { lidSwitch = LidSwitch() }
                return marker.set($0) { lidSwitch.set($0) }
            },
            startWatchdog: { watchdog = WatchdogProcess.start(); return watchdog != nil },
            beat: { watchdog?.beat() ?? false },
            endWatchdog: { watchdog?.end(isClear: $0); watchdog = nil },
            isLidClosed: { PowerState.root("AppleClamshellState") as? Bool ?? false },
            hasExternalDisplay: { PowerState.hasExternalDisplay() },
            isBuiltInScreenOn: { PowerState.isBuiltInScreenOn() },
            turnScreenOff: { PowerState.turnScreenOff() },
            timeAsleep: { PowerClock.asleep() },
            lastSleepReason: { PowerState.root("Last Sleep Reason") as? String },
            timeWithoutInput: { PowerState.timeWithoutInput() },
            isDisplayHeld: { PowerState.isDisplayHeld() },
            now: { PowerClock.awake() },
            owesClear: !isRecovered)
    }
}

enum PowerState {
    /// A property of the kernel's power manager.
    static func root(_ key: String) -> Any? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
    }

    /// Nil when macOS does not say.
    private static func displays() -> [CGDirectDisplayID]? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else { return nil }
        return Array(displays.prefix(Int(count)))
    }

    /// True when unknown: such a display would be darkened by mistake.
    static func hasExternalDisplay() -> Bool {
        displays()?.contains { CGDisplayIsBuiltin($0) == 0 } ?? true
    }

    static func isBuiltInScreenOn() -> Bool {
        displays()?.contains { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsAsleep($0) == 0 } ?? false
    }

    static func timeWithoutInput() -> TimeInterval {
        // kCGAnyInputEventType, which Swift does not import.
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    /// True when unknown: a video or a call would go dark by mistake.
    static func isDisplayHeld() -> Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let levels = status?.takeRetainedValue() as? [String: Int] else { return true }
        return [kIOPMAssertPreventUserIdleDisplaySleep as String, kIOPMAssertionTypeNoDisplaySleep as String]
            .contains { levels[$0, default: 0] != 0 }
    }

    /// Every display goes dark, and the session locks by macOS's own setting.
    static func turnScreenOff() {
        let pmset = Process()
        pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        pmset.arguments = ["displaysleepnow"]
        try? pmset.run()
    }
}
