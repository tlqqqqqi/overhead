import Foundation

/// One short yt-dlp run whose standard output is read whole once it ends (`-J`, `--print`):
/// the runner pattern of the playlist and metadata runs, with a time limit. `done` gets the
/// output lines on exit 0, nil on any failure, a launch error or the limit; never after
/// `cancel`.
@MainActor
final class YtDlpOutputRun {
    private let runner: any ProcessRunning
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var process: (any RunningProcess)?
    private var done: (@MainActor ([String]?) -> Void)?
    private var output: [String] = []

    init(
        runner: any ProcessRunning,
        after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void
    ) {
        self.runner = runner
        self.after = after
    }

    var isRunning: Bool { done != nil }

    func start(tools: DownloadTools, arguments: [String], timeout: TimeInterval, done: @escaping @MainActor ([String]?) -> Void) {
        guard self.done == nil else { return }
        self.done = done
        output = []
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        do {
            process = try runner.run(
                tools.ytDlp, arguments: arguments,
                environment: YtDlpCommand.environment(base: ProcessInfo.processInfo.environment, tools: tools),
                stdout: { [weak self] line in main { self?.output.append(line) } },
                stderr: { _ in },
                exit: { [weak self] status in
                    main {
                        guard let self else { return }
                        self.finish(status == 0 ? self.output : nil)
                    }
                }
            )
        } catch {
            process = nil
            finish(nil)
            return
        }
        after(timeout) { [weak self] in
            guard let self, self.done != nil else { return }
            self.process?.terminate()
            self.finish(nil)
        }
    }

    func cancel() {
        done = nil
        process?.terminate()
        process = nil
    }

    /// Stops the run and answers nil (a cancelled task still gets its answer).
    func stop() {
        guard done != nil else { return }
        process?.terminate()
        finish(nil)
    }

    private func finish(_ lines: [String]?) {
        process = nil
        let done = self.done
        self.done = nil
        done?(lines)
    }
}

/// Whether a copied link holds a video, checked quietly before its card is raised: an X post
/// may be text or photos only. A fake in tests.
@MainActor
protocol LinkVideoChecking: AnyObject {
    /// `done` is called once on the main actor, false when the run failed (network, login, no
    /// video); never after `cancel`.
    func check(_ link: URL, done: @escaping @MainActor (Bool) -> Void)
    func cancel()
}

enum LinkVideoCheck {
    /// An X post: raised only once the check finds a video in it. Pasted and dropped posts
    /// keep their card at once.
    static func needsCheck(_ url: URL) -> Bool {
        let site = VideoLink.site(of: url)
        return site == "X" && VideoLink.isSupported(url)
    }

    static let xHosts: Set<String> = ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"]

    /// What the check runs on: "https://x.com/i/status/<number>" of an https post link on X's
    /// own hosts, so neither the account nor the clipboard's query leaves the Mac; nil for
    /// anything else, which is then never checked or offered.
    static func probeLink(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", xHosts.contains((url.host() ?? "").lowercased()) else { return nil }
        var parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, parts[0] == "i", parts[1] == "web" { parts.removeFirst() }
        guard parts.count >= 3, !parts[0].isEmpty, parts[1] == "status",
              !parts[2].isEmpty, parts[2].allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        return URL(string: "https://x.com/i/status/\(parts[2])")
    }

    /// `yt-dlp -J`: the post's info as one JSON object, nothing downloaded. No browser cookies:
    /// reading them may ask for the Keychain, and this check must stay silent; `--ignore-config`
    /// so a yt-dlp config file cannot add them either.
    static func arguments(link: URL, jsRuntime: URL?) throws(DownloadError) -> [String] {
        guard VideoLink.isWebLink(link) else { throw .notAWebLink }
        let runtime = jsRuntime.map { ["--js-runtimes", "deno:\($0.path)"] } ?? []
        return ["--ignore-config"] + runtime + ["-J", "--color", "never", "--", link.absoluteString]
    }

    /// The JSON names a format with a video track (an animated GIF's mp4 names no codec), or a
    /// list with such an entry (a post with several videos).
    static func hasVideo(_ text: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let info = object as? [String: Any]
        else { return false }
        return hasVideo(info)
    }

    private static func hasVideo(_ info: [String: Any]) -> Bool {
        if info["_type"] as? String == "playlist" {
            return (info["entries"] as? [Any] ?? []).contains { ($0 as? [String: Any]).map(hasVideo) ?? false }
        }
        let formats = info["formats"] as? [[String: Any]] ?? []
        return formats.contains { ($0["vcodec"] as? String)?.lowercased() != "none" }
    }
}

/// The X check: one `-J` run, at most `timeout`.
@MainActor
final class YtDlpLinkVideoChecker: LinkVideoChecking {
    static let timeout: TimeInterval = 20

    private let locate: () -> Result<DownloadTools, DownloadError>
    private let run: YtDlpOutputRun
    private let parse: @Sendable (String) async -> Bool
    /// The answer being read off the main actor.
    private var parsing: Task<Void, Never>?

    init(
        runner: any ProcessRunning = SystemProcessRunner(),
        locate: @escaping () -> Result<DownloadTools, DownloadError> = { ToolLocator.locate() },
        after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
        },
        parse: @escaping @Sendable (String) async -> Bool = { text in
            await Task.detached(priority: .utility) { LinkVideoCheck.hasVideo(text) }.value
        }
    ) {
        self.locate = locate
        self.parse = parse
        run = YtDlpOutputRun(runner: runner, after: after)
    }

    func check(_ link: URL, done: @escaping @MainActor (Bool) -> Void) {
        guard !run.isRunning, parsing == nil else { return }
        guard let tools = try? locate().get(), let arguments = try? LinkVideoCheck.arguments(link: link, jsRuntime: tools.deno) else {
            done(false)
            return
        }
        run.start(tools: tools, arguments: arguments, timeout: Self.timeout) { [weak self] lines in
            guard let self, let lines else {
                done(false)
                return
            }
            let text = lines.joined(separator: "\n")
            let parse = self.parse
            parsing = Task { [weak self] in
                let found = await parse(text)
                guard let self, !Task.isCancelled, self.parsing != nil else { return }
                self.parsing = nil
                done(found)
            }
        }
    }

    func cancel() {
        run.cancel()
        parsing?.cancel()
        parsing = nil
    }
}
