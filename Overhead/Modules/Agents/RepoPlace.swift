import Foundation

/// Where a session works, as its title says it: the project (the repository's folder; for a
/// git worktree, the main repository's folder) and the checked-out branch.
///
/// Read from the files, never by running git: walk up from `cwd` to the first `.git`; a folder
/// is a repository, a file is a worktree (`gitdir: <main>/.git/worktrees/<name>`) whose own
/// `HEAD` names its branch.
struct RepoPlace: Equatable, Sendable {
    var project: String
    /// The branch, or a short commit for a detached HEAD; nil outside a repository.
    var branch: String?
    /// The project's folder: the main repository for a worktree, the folder itself outside
    /// git. Two projects of one name are told apart by it.
    var root: String = ""

    /// "Overhead · feature-branch", or just the project.
    var title: String {
        guard let branch, !branch.isEmpty else { return project }
        return project.isEmpty ? branch : "\(project) · \(branch)"
    }

    static func locate(_ cwd: String, fileManager: FileManager = .default) -> RepoPlace {
        guard !cwd.isEmpty else { return RepoPlace(project: "", branch: nil, root: "") }
        let start = URL(fileURLWithPath: cwd).standardizedFileURL
        var folder = start
        while true {
            let dotGit = folder.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isFolder) {
                if isFolder.boolValue {
                    return RepoPlace(
                        project: folder.lastPathComponent, branch: branch(head: dotGit.appendingPathComponent("HEAD")), root: folder.path
                    )
                }
                return worktree(at: folder, dotGit: dotGit)
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path || folder.path == "/" { break }
            folder = parent
        }
        return RepoPlace(project: start.lastPathComponent, branch: nil, root: start.path)
    }

    /// A `.git` file: `gitdir: <path>`, absolute or relative to the worktree.
    private static func worktree(at folder: URL, dotGit: URL) -> RepoPlace {
        let text = (try? String(contentsOf: dotGit, encoding: .utf8)) ?? ""
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let prefix = "gitdir:"
        var gitdir: URL?
        if line.hasPrefix(prefix) {
            let path = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty {
                gitdir = path.hasPrefix("/")
                    ? URL(fileURLWithPath: path).standardizedFileURL
                    : folder.appendingPathComponent(path).standardizedFileURL
            }
        }
        let branch = gitdir.flatMap { branch(head: $0.appendingPathComponent("HEAD")) }
        let main = mainRoot(worktree: folder, gitdir: gitdir)
        return RepoPlace(project: main.lastPathComponent, branch: branch, root: main.path)
    }

    /// `<main>/.git/worktrees/<name>` names the main repository; failing that, a worktree kept
    /// in `<main>/.worktrees/<name>`; failing that, the worktree's own folder.
    private static func mainRoot(worktree: URL, gitdir: URL?) -> URL {
        if let gitdir {
            let parts = gitdir.pathComponents
            if let index = parts.lastIndex(of: ".git"), index > 0,
               parts.indices.contains(index + 1), parts[index + 1] == "worktrees" {
                var main = gitdir
                for _ in index..<parts.count { main.deleteLastPathComponent() }
                return main.standardizedFileURL
            }
        }
        let parent = worktree.deletingLastPathComponent()
        if parent.lastPathComponent == ".worktrees" {
            return parent.deletingLastPathComponent()
        }
        return worktree
    }

    /// `ref: refs/heads/<branch>`, or a commit hash shortened to 7.
    private static func branch(head: URL) -> String? {
        guard let text = try? String(contentsOf: head, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = "ref:"
        if line.hasPrefix(ref) {
            let target = line.dropFirst(ref.count).trimmingCharacters(in: .whitespaces)
            let heads = "refs/heads/"
            return target.hasPrefix(heads) ? String(target.dropFirst(heads.count)) : target
        }
        guard line.count >= 7, line.allSatisfy(\.isHexDigit) else { return nil }
        return String(line.prefix(7))
    }
}

/// One read per working folder: hook events arrive many times a second, the branch rarely
/// changes. A new prompt forgets the folder, so a checkout shows up at the next turn.
struct RepoPlaceCache {
    private var places: [String: RepoPlace] = [:]

    mutating func place(for cwd: String) -> RepoPlace {
        if let place = places[cwd] { return place }
        let place = RepoPlace.locate(cwd)
        places[cwd] = place
        return place
    }

    mutating func forget(_ cwd: String) {
        places[cwd] = nil
    }
}
