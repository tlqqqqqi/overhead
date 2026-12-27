import Foundation
import Observation

/// One row of Settings > Agents.
struct HarnessRow: Identifiable, Equatable {
    let id: String
    let name: String
    let isFound: Bool
    let isConnected: Bool
    /// Connected by another version of Overhead: Connect once more brings this one's hooks.
    let isOutdated: Bool
    /// Every file it needs ships in this build.
    let isAvailable: Bool
    let notTested: Bool
    let hint: String?
    /// The last Connect or Disconnect's outcome, or why it stopped.
    let message: String?

    var status: String {
        if !isAvailable { return "Not in this version of Overhead" }
        if isOutdated { return "Update available" }
        if isConnected { return "Connected" }
        return isFound ? "Found" : "Not found"
    }

    var actionTitle: String { isOutdated ? "Update\u{2026}" : isConnected ? "Disconnect" : "Connect\u{2026}" }
    var canAct: Bool { isAvailable && (isConnected || isOutdated || isFound) }
}

/// Settings' view of the connectors: rows, the preview before Connect, and the outcomes.
@MainActor
@Observable
final class HarnessConnectorStore {
    private let connectors: [HarnessConnector]
    private(set) var rows: [HarnessRow] = []
    /// The plan shown in the preview sheet.
    var preview: HarnessPlan?
    private var messages: [String: String] = [:]

    init(environment: HarnessEnvironment = .live) {
        connectors = HarnessCatalog.connectors(environment)
        refresh()
    }

    func refresh() {
        rows = connectors.map { connector in
            HarnessRow(id: connector.id, name: connector.name, isFound: connector.isFound,
                       isConnected: connector.isConnected, isOutdated: connector.isOutdated, isAvailable: connector.isAvailable,
                       notTested: connector.notTested, hint: connector.hint, message: messages[connector.id])
        }
    }

    /// Connect asks first: the plan goes to the preview; a plan with nothing to write says so.
    func requestConnect(_ id: String) {
        guard let connector = connector(id) else { return }
        do {
            let plan = try connector.plan()
            if plan.visibleChanges.isEmpty {
                messages[id] = (plan.notes + plan.userEdited).first ?? "Already connected; nothing to change."
            } else {
                preview = plan
            }
        } catch {
            messages[id] = error.localizedDescription
        }
        refresh()
    }

    func confirmPreview() {
        guard let plan = preview, let connector = connector(plan.harness) else { return }
        preview = nil
        let isUpdate = connector.isOutdated
        do {
            let result = try connector.commit(plan)
            // An agent loads its plugin when it starts.
            let isNewPlugin = plan.visibleChanges.contains { $0.kind == .copy && $0.before != nil && connector.isPluginPath($0.path) }
            messages[plan.harness] = describe(result, done: isUpdate ? "Updated" : "Connected")
                + (isNewPlugin ? " Restart \(connector.name) to load it." : "")
        } catch {
            messages[plan.harness] = error.localizedDescription
        }
        refresh()
    }

    func cancelPreview() { preview = nil }

    func disconnect(_ id: String) {
        guard let connector = connector(id) else { return }
        do {
            let result = try connector.disconnect()
            messages[id] = describe(result, done: "Disconnected")
        } catch {
            messages[id] = error.localizedDescription
        }
        refresh()
    }

    private func connector(_ id: String) -> HarnessConnector? { connectors.first { $0.id == id } }

    private func describe(_ result: HarnessResult, done: String) -> String {
        ([done + "."] + result.notes + result.userEdited).joined(separator: " ")
    }
}
