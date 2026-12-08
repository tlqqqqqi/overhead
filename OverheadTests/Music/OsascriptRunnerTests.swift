import Foundation
import Testing
@testable import Overhead

/// A crash: nSAppleScript on a background queue spun the main run loop's timers there.
/// QuickTime scripts now run in /usr/bin/osascript and answer plain text.
struct OsascriptRunnerTests {
    let sep = "\u{1F}"

    @Test func parsesFiveFields() {
        let text = ["Clip, \"one\".mov", "true", "12500", "60000", "/tmp/a.mov"].joined(separator: sep) + "\n"
        #expect(AppleScriptQuickTime.parse(text) == QuickTimeState(
            name: "Clip, \"one\".mov", isPlaying: true, currentTime: 12.5, duration: 60, path: "/tmp/a.mov"))
    }

    @Test func emptyPathAndCommaDecimal() {
        let text = ["A", "false", "12,5", "3000", ""].joined(separator: sep)
        #expect(AppleScriptQuickTime.parse(text) == QuickTimeState(
            name: "A", isPlaying: false, currentTime: 0.0125, duration: 3, path: nil))
    }

    @Test func emptyOrMalformedIsNil() {
        #expect(AppleScriptQuickTime.parse("") == nil)
        #expect(AppleScriptQuickTime.parse("\n") == nil)
        #expect(AppleScriptQuickTime.parse(["A", "maybe", "1", "2", ""].joined(separator: sep)) == nil)
        #expect(AppleScriptQuickTime.parse(["A", "true", "x", "2", ""].joined(separator: sep)) == nil)
        #expect(AppleScriptQuickTime.parse("A,true,1,2,") == nil)
    }

    @Test func scriptGoesAsOneArgumentAfterE() {
        let script = "return \"a; rm -rf ~\" & 'b'"
        #expect(OsascriptRunner().arguments(script) == ["-e", script])
        #expect(OsascriptRunner().executable == "/usr/bin/osascript")
    }

    @Test func runnerReturnsOutput() {
        #expect(OsascriptRunner().run("return \"hi\"") == "hi")
    }

    @Test func hungRunnerIsTerminatedAndAnswersNil() {
        let runner = OsascriptRunner(executable: "/bin/sleep", arguments: { _ in ["5"] }, limit: 0.5)
        let start = Date()
        #expect(runner.run("x") == nil)
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @MainActor @Test func realReadDoesNotCrash() async {
        let state: QuickTimeState?? = await withCheckedContinuation { c in
            AppleScriptQuickTime().read { c.resume(returning: $0) }
        }
        #expect(state != nil) // reached the callback; the inner value may be nil
    }
}
