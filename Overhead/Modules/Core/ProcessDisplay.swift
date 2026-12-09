import AppKit
import Darwin
import SwiftUI

// How a process is named and drawn wherever processes are listed: the VPN tab's Connections,
// System's Top processes and per-app network. The rules are pure over (executable path,
// process name, working folder); the libproc readers and the icon cache sit beside them.

/// A process as a list shows it: a name and what stands at its left.
struct ProcessDisplay: Hashable, Sendable {
    enum Icon: Hashable, Sendable {
        /// The Finder icon of this `.app` or `.appex` bundle.
        case bundle(String)
        /// An image in the asset catalog; `template` ones take the label colour.
        case logo(String, template: Bool)
        /// A command-line tool.
        case terminal
    }

    var name: String
    var icon: Icon
}

enum ProcessNaming {
    /// `app` folds a helper into its app's name (one row per app, as the VPN list groups);
    /// `process` keeps the process's own name with its app's icon (one row per process).
    enum Scope: Sendable { case app, process }

    static let separator = " \u{00B7} "

    static func display(path: String?, processName: String, cwd: String?, scope: Scope) -> ProcessDisplay {
        guard let path else { return ProcessDisplay(name: processName, icon: .terminal) }
        let executable = (path as NSString).lastPathComponent
        // Command-line agents set their process name to a version ("2.1.337"): they are named
        // after the folder they work in.
        if path.contains("/claude/versions/") || executable == "claude" {
            return ProcessDisplay(name: agentName("Claude Code", cwd: cwd), icon: logo(.claude))
        }
        if executable == "codex" {
            return ProcessDisplay(name: agentName("Codex", cwd: cwd), icon: logo(.codex))
        }
        if executable == "omp" {
            return ProcessDisplay(name: agentName(AgentKind.omp.name, cwd: cwd), icon: logo(.omp))
        }
        if executable == "opencode" {
            return ProcessDisplay(name: agentName(AgentKind.opencode.name, cwd: cwd), icon: logo(.opencode))
        }
        let ownName = processName.isEmpty ? executable : processName
        if let appex = appex(in: path) {
            let app = outerApp(in: appex)
            let name: String
            switch scope {
            case .app: name = app.map { bundleName($0) + " extension" } ?? bundleName(appex)
            case .process: name = ownName
            }
            return ProcessDisplay(name: name, icon: .bundle(app ?? appex))
        }
        if let app = outerApp(in: path) {
            return ProcessDisplay(name: scope == .app ? bundleName(app) : ownName, icon: .bundle(app))
        }
        // The executable's file name is never cut short, unlike nettop's 15 characters.
        return ProcessDisplay(name: executable.isEmpty ? processName : executable, icon: .terminal)
    }

    /// The outermost `.app` the path runs inside: helpers nest apps within apps.
    static func outerApp(in path: String) -> String? { bundle(in: path, ext: ".app") }

    /// The `.appex` extension the path runs inside.
    static func appex(in path: String) -> String? { bundle(in: path, ext: ".appex") }

    private static func bundle(in path: String, ext: String) -> String? {
        let tail = path.hasSuffix(ext) ? path + "/" : path
        guard let range = tail.range(of: ext + "/") else { return nil }
        return String(tail[..<range.lowerBound]) + ext
    }

    private static func bundleName(_ bundle: String) -> String {
        ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    private static func agentName(_ agent: String, cwd: String?) -> String {
        let folder = cwd.map { ($0 as NSString).lastPathComponent } ?? ""
        return folder.isEmpty || folder == "/" ? agent : agent + separator + folder
    }

    private static func logo(_ agent: AgentKind) -> ProcessDisplay.Icon {
        let logo = ProviderLogo(agent)
        return .logo(logo.assetName, template: logo.tint == .label)
    }
}

/// Read-only libproc lookups; nil when the process is gone or not ours to read.
enum ProcessLookup {
    /// The full process name (`proc_name`).
    static func name(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The executable's path (`proc_pidpath`).
    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The current working folder (`PROC_PIDVNODEPATHINFO`, libproc.h / sys/proc_info.h).
    static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// The live display of a pid, `name` standing in when its path cannot be read.
    static func display(pid: Int32, name: String, scope: ProcessNaming.Scope) -> ProcessDisplay {
        guard let path = path(of: pid) else { return ProcessNaming.display(path: nil, processName: name, cwd: nil, scope: scope) }
        return ProcessNaming.display(path: path, processName: name, cwd: needsFolder(path) ? workingDirectory(of: pid) : nil, scope: scope)
    }

    /// The folder is read only for the agents that are named after it.
    static func needsFolder(_ path: String) -> Bool {
        let executable = (path as NSString).lastPathComponent
        return path.contains("/claude/versions/") || ["claude", "codex", "omp", "opencode"].contains(executable)
    }
}

/// Bundle icons, read once per path on the main actor.
@MainActor
enum ProcessIcons {
    private static var cache: [String: NSImage?] = [:]

    static func image(forBundle path: String) -> NSImage? {
        if let cached = cache[path] { return cached }
        let image = FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
        // A small cache: a list shows tens of apps.
        if cache.count > 256 { cache.removeAll() }
        cache[path] = image
        return image
    }
}

/// A process's icon at list size: the bundle's own, an agent's logo, or a symbol for a
/// command-line tool (`app.dashed` for a bundle that is gone).
struct ProcessIconView: View {
    let icon: ProcessDisplay.Icon
    var size: CGFloat = 16

    var body: some View {
        Group {
            switch icon {
            case .bundle(let path):
                if let image = ProcessIcons.image(forBundle: path) {
                    Image(nsImage: image).resizable().interpolation(.high)
                } else {
                    symbol("app.dashed")
                }
            case .logo(let name, let template):
                Image(name)
                    .renderingMode(template ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(.primary)
                    .padding(size / 16)
            case .terminal:
                symbol("terminal")
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.75, weight: .medium))
            .foregroundStyle(.secondary)
    }
}

/// A process list that scrolls inside its frame only when its rows do not fit, without
/// indicators: System's Top processes and the VPN tab's Connections scroll alike.
struct ScrollingRows<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.staticListRender) private var staticRender

    var body: some View {
        if staticRender {
            // ImageRenderer draws no ScrollView content: renders show the top rows, clipped.
            VStack(spacing: 0) { content }
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 0) { content }
                ScrollView {
                    VStack(spacing: 0) { content }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

extension EnvironmentValues {
    /// Set by render tests only: lists draw their top rows instead of a ScrollView.
    @Entry var staticListRender = false
}
