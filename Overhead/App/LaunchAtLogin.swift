import Foundation
import Observation
import ServiceManagement

/// The part of `SMAppService` that launch at login uses, so tests can swap in a fake.
protocol LoginItemService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Launch at login for Overhead itself, driven by the real service status rather than a stored
/// preference: the user can change it in System Settings at any time.
@MainActor
@Observable
final class LaunchAtLogin {
    enum State: Equatable {
        /// Registered and allowed to run at login.
        case on
        /// Not registered.
        case off
        /// Registered, but the user has to allow it in System Settings > Login Items.
        case needsApproval
        /// The system cannot find the app (for example, it runs from a build folder).
        case unavailable
    }

    private(set) var state: State
    private(set) var lastError: Error?

    /// What the toggle shows: on once registered, even while approval is pending.
    var isOn: Bool { state == .on || state == .needsApproval }

    private let service: LoginItemService

    init(service: LoginItemService = SMAppService.mainApp) {
        self.service = service
        self.state = Self.state(for: service.status)
    }

    func setEnabled(_ enabled: Bool) {
        lastError = nil
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch let error as NSError where Self.isAlreadyInWantedState(error, enabling: enabled) {
            // Already registered or already gone: the status read below is the truth.
        } catch {
            lastError = error
        }
        refresh()
    }

    func refresh() {
        state = Self.state(for: service.status)
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func state(for status: SMAppService.Status) -> State {
        switch status {
        case .enabled: .on
        case .notRegistered: .off
        case .requiresApproval: .needsApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    /// Service Management reports its codes in these domains; the same numbers elsewhere mean
    /// something else (12 is ENOMEM in POSIX).
    private static let serviceManagementDomains: Set<String> = [
        SMAppServiceErrorDomain,
        kSMErrorDomainFramework as String,
    ]

    private static func isAlreadyInWantedState(_ error: NSError, enabling: Bool) -> Bool {
        guard serviceManagementDomains.contains(error.domain) else { return false }
        return enabling
            ? error.code == Int(kSMErrorAlreadyRegistered)
            : error.code == Int(kSMErrorJobNotFound)
    }
}
