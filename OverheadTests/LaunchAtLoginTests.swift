import Foundation
import ServiceManagement
import Testing
@testable import Overhead

/// A stand-in for `SMAppService.mainApp`: it records calls and changes status like the real one.
final class FakeLoginItemService: LoginItemService {
    var status: SMAppService.Status
    var registerError: Error?
    var unregisterError: Error?
    var statusAfterRegister: SMAppService.Status = .enabled
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0

    init(status: SMAppService.Status) { self.status = status }

    func register() throws {
        registerCalls += 1
        if let registerError { throw registerError }
        status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }
}

private func serviceManagementError(_ code: Int) -> NSError {
    NSError(domain: SMAppServiceErrorDomain, code: code)
}

@MainActor
struct LaunchAtLoginTests {
    @Test(arguments: [
        (SMAppService.Status.enabled, LaunchAtLogin.State.on),
        (.notRegistered, .off),
        (.requiresApproval, .needsApproval),
        (.notFound, .unavailable),
    ])
    func stateFollowsTheServiceStatus(status: SMAppService.Status, expected: LaunchAtLogin.State) {
        let model = LaunchAtLogin(service: FakeLoginItemService(status: status))
        #expect(model.state == expected)
    }

    @Test func togglingOnRegistersAndReadsTheStatusBack() {
        let service = FakeLoginItemService(status: .notRegistered)
        let model = LaunchAtLogin(service: service)
        model.setEnabled(true)
        #expect(service.registerCalls == 1)
        #expect(model.state == .on)
        #expect(model.lastError == nil)
    }

    @Test func registeringThatNeedsApprovalShowsNeedsApproval() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.statusAfterRegister = .requiresApproval
        let model = LaunchAtLogin(service: service)
        model.setEnabled(true)
        #expect(model.state == .needsApproval)
        #expect(model.isOn)
    }

    @Test func togglingOffUnregisters() {
        let service = FakeLoginItemService(status: .enabled)
        let model = LaunchAtLogin(service: service)
        model.setEnabled(false)
        #expect(service.unregisterCalls == 1)
        #expect(model.state == .off)
    }

    @Test func aFailedRegisterKeepsTheRealStatusAndReportsTheError() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.registerError = serviceManagementError(Int(kSMErrorInvalidSignature))
        let model = LaunchAtLogin(service: service)
        model.setEnabled(true)
        #expect(model.state == .off)
        #expect(model.lastError != nil)
    }

    @Test func alreadyInTheWantedStateIsNotAnError() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.unregisterError = serviceManagementError(Int(kSMErrorJobNotFound))
        let model = LaunchAtLogin(service: service)
        model.setEnabled(false)
        #expect(model.state == .off)
        #expect(model.lastError == nil)
    }

    @Test func alreadyRegisteredIsNotAnError() {
        let service = FakeLoginItemService(status: .enabled)
        service.registerError = serviceManagementError(Int(kSMErrorAlreadyRegistered))
        let model = LaunchAtLogin(service: service)
        model.setEnabled(true)
        #expect(model.state == .on)
        #expect(model.lastError == nil)
    }

    @Test func aSameNumberedErrorFromAnotherDomainIsReported() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.registerError = NSError(domain: NSPOSIXErrorDomain, code: Int(kSMErrorAlreadyRegistered))
        let model = LaunchAtLogin(service: service)
        model.setEnabled(true)
        #expect(model.state == .off)
        #expect(model.lastError != nil)
    }

    @Test func refreshPicksUpAChangeMadeInSystemSettings() {
        let service = FakeLoginItemService(status: .requiresApproval)
        let model = LaunchAtLogin(service: service)
        service.status = .enabled
        model.refresh()
        #expect(model.state == .on)
    }
}
