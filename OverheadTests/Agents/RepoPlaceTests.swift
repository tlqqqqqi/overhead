import Foundation
import Testing
@testable import Overhead

/// Project and branch from fake repositories in a temporary directory.
struct RepoPlaceTests {
    /// A fresh temporary folder, removed by the caller.
    private func tempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("repo-place-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func mkdir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @Test func aRepositoryGivesItsFolderAndBranch() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("Overhead")
        try write("ref: refs/heads/feature-branch\n", to: repo.appendingPathComponent(".git/HEAD"))
        try mkdir(repo.appendingPathComponent("Sources/App"))

        let fromRoot = RepoPlace.locate(repo.path)
        #expect(fromRoot == RepoPlace(project: "Overhead", branch: "feature-branch", root: repo.path))
        #expect(fromRoot.title == "Overhead · feature-branch")
        #expect(RepoPlace.locate(repo.appendingPathComponent("Sources/App").path) == fromRoot)
    }

    @Test func aBranchWithSlashesIsKeptWhole() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("Atlas")
        try write("ref: refs/heads/feature/editor\n", to: repo.appendingPathComponent(".git/HEAD"))
        #expect(RepoPlace.locate(repo.path).branch == "feature/editor")
    }

    @Test func aDetachedHeadShowsItsShortCommit() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("Atlas")
        try write("6138a1a0c2f7e9d1b2c3d4e5f60718293a4b5c6d\n", to: repo.appendingPathComponent(".git/HEAD"))
        #expect(RepoPlace.locate(repo.path).branch == "6138a1a")
    }

    @Test func aWorktreeIsTheMainProjectWithTheWorktreesBranch() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("Overhead")
        try write("ref: refs/heads/main\n", to: main.appendingPathComponent(".git/HEAD"))
        let gitdir = main.appendingPathComponent(".git/worktrees/FEAT-4-agents")
        try write("ref: refs/heads/FEAT-4-agents\n", to: gitdir.appendingPathComponent("HEAD"))
        let tree = main.appendingPathComponent(".worktrees/FEAT-4-agents")
        try write("gitdir: \(gitdir.path)\n", to: tree.appendingPathComponent(".git"))
        try mkdir(tree.appendingPathComponent("Overhead/Modules"))

        let place = RepoPlace.locate(tree.appendingPathComponent("Overhead/Modules").path)
        #expect(place == RepoPlace(project: "Overhead", branch: "FEAT-4-agents", root: main.path))
        #expect(place.title == "Overhead · FEAT-4-agents")
    }

    @Test func aRelativeGitdirIsReadFromTheWorktree() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("Atlas")
        try write("ref: refs/heads/ATL-10-editor\n", to: main.appendingPathComponent(".git/worktrees/ATL-10-editor/HEAD"))
        let tree = main.appendingPathComponent(".worktrees/ATL-10-editor")
        try write("gitdir: ../../.git/worktrees/ATL-10-editor\n", to: tree.appendingPathComponent(".git"))
        #expect(RepoPlace.locate(tree.path) == RepoPlace(project: "Atlas", branch: "ATL-10-editor", root: main.path))
    }

    @Test func aWorktreeWhoseGitdirIsUnreadableStillNamesTheMainProject() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = root.appendingPathComponent("Atlas/.worktrees/ATL-10-editor")
        try write("gitdir: /nowhere/at/all\n", to: tree.appendingPathComponent(".git"))
        #expect(RepoPlace.locate(tree.path) == RepoPlace(project: "Atlas", branch: nil, root: root.appendingPathComponent("Atlas").path))
    }

    @Test func outsideAnyRepositoryTheFolderNameIsTheProject() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("scratchpad")
        try mkdir(folder)
        let place = RepoPlace.locate(folder.path)
        #expect(place == RepoPlace(project: "scratchpad", branch: nil, root: folder.path))
        #expect(place.title == "scratchpad")
    }

    @Test func anEmptyCwdHasNoProject() {
        #expect(RepoPlace.locate("").project.isEmpty)
    }

    @Test func theCacheReadsEachFolderOnceUntilForgotten() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("Overhead")
        let head = repo.appendingPathComponent(".git/HEAD")
        try write("ref: refs/heads/one\n", to: head)
        var cache = RepoPlaceCache()
        #expect(cache.place(for: repo.path).branch == "one")
        try write("ref: refs/heads/two\n", to: head)
        #expect(cache.place(for: repo.path).branch == "one")
        cache.forget(repo.path)
        #expect(cache.place(for: repo.path).branch == "two")
    }
}
