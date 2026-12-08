import Foundation
import Testing
@testable import Overhead

struct ConversionBoardTests {
    private let folder = URL(fileURLWithPath: "/tmp/out", isDirectory: true)

    private func file(_ n: Int) -> URL { URL(fileURLWithPath: "/tmp/in/\(n).png") }

    private func add(_ board: inout ConversionBoard, _ n: Int) -> ConversionJob {
        board.add([file(n)], action: .pngToJPG, destination: folder, owner: .dropped)
    }

    private func applied(_ board: inout ConversionBoard, _ event: ConversionEvent, to id: UUID, now: TimeInterval) -> Bool {
        board.apply(event, to: id, now: now)
    }

    private func phase(_ board: ConversionBoard, _ id: UUID) -> ConversionJob.Phase? {
        board.jobs.first { $0.id == id }?.phase
    }

    @Test func atMostTwoRunAndTheRestQueueInOrder() {
        var board = ConversionBoard()
        let a = add(&board, 1), b = add(&board, 2), c = add(&board, 3), d = add(&board, 4)
        #expect(a.isRunning && b.isRunning)
        #expect(c.phase == .queued && d.phase == .queued)
        #expect(board.running.count == 2)
        #expect(board.promote().isEmpty)

        board.apply(.done(folder.appendingPathComponent("1 (JPG).jpg")), to: a.id, now: 1)
        // The oldest queued job goes first.
        #expect(board.promote().map(\.id) == [c.id])
        #expect(phase(board, d.id) == .queued)
        board.apply(.failed("No"), to: b.id, now: 2)
        #expect(board.promote().map(\.id) == [d.id])
    }

    @Test func eachJobHasItsOwnIdAndOwner() {
        var board = ConversionBoard()
        let a = board.add([file(1)], action: .pngToJPG, destination: folder, owner: .dropped)
        let b = board.add([file(1)], action: .pngToJPG, destination: folder, owner: .shelf)
        #expect(a.id != b.id)
        #expect(a.owner == .dropped && b.owner == .shelf)
        #expect(a.inputs == [file(1)] && a.action == .pngToJPG && a.destination == folder)
    }

    @Test func theRunnerMovesThroughItsStates() {
        var board = ConversionBoard()
        let job = add(&board, 1)
        #expect(job.phase == .processing(nil))
        board.apply(.waiting("Waiting for Pages"), to: job.id, now: 0)
        #expect(phase(board, job.id) == .waiting("Waiting for Pages"))
        board.apply(.processing(0.4), to: job.id, now: 0)
        #expect(phase(board, job.id) == .processing(0.4))
        board.apply(.validating, to: job.id, now: 0)
        #expect(phase(board, job.id) == .validating)
        board.apply(.publishing, to: job.id, now: 0)
        #expect(phase(board, job.id) == .publishing)
        let result = folder.appendingPathComponent("1 (JPG).jpg")
        #expect(applied(&board, .done(result), to: job.id, now: 5))
        #expect(phase(board, job.id) == .done(result))
        #expect(board.jobs.first?.result == result)
        #expect(board.running.isEmpty)
    }

    @Test func lateEventsAfterDoneAreIgnored() {
        var board = ConversionBoard()
        let job = add(&board, 1)
        let result = folder.appendingPathComponent("1 (JPG).jpg")
        board.apply(.done(result), to: job.id, now: 1)
        #expect(!applied(&board, .failed("late"), to: job.id, now: 2))
        #expect(!applied(&board, .processing(0.5), to: job.id, now: 2))
        #expect(!applied(&board, .done(folder), to: job.id, now: 2))
        #expect(phase(board, job.id) == .done(result))
    }

    @Test func lateEventsAfterFailedAreIgnored() {
        var board = ConversionBoard()
        let job = add(&board, 1)
        board.apply(.failed("Broken"), to: job.id, now: 1)
        #expect(!applied(&board, .done(folder), to: job.id, now: 2))
        #expect(!applied(&board, .publishing, to: job.id, now: 2))
        #expect(phase(board, job.id) == .failed("Broken"))
        #expect(board.jobs.first?.failure == "Broken")
    }

    @Test func aCancelledJobLeavesAndLateEventsDoNotBringItBack() {
        var board = ConversionBoard()
        let job = add(&board, 1)
        #expect(applied(&board, .cancelled, to: job.id, now: 1))
        #expect(board.jobs.isEmpty)
        #expect(!applied(&board, .done(folder), to: job.id, now: 2))
        #expect(board.jobs.isEmpty)
    }

    @Test func aQueuedJobGetsNoEventsUntilItRuns() {
        var board = ConversionBoard()
        _ = add(&board, 1)
        _ = add(&board, 2)
        let queued = add(&board, 3)
        #expect(!applied(&board, .done(folder), to: queued.id, now: 1))
        #expect(phase(board, queued.id) == .queued)
    }

    @Test func retryRunsAFailedJobAgainOrQueuesIt() {
        var board = ConversionBoard()
        let a = add(&board, 1)
        board.apply(.failed("No"), to: a.id, now: 1)
        let again = board.retry(a.id)
        #expect(again?.id == a.id)
        #expect(phase(board, a.id) == .processing(nil))
        #expect(board.jobs.first { $0.id == a.id }?.ended == nil)

        // With two running, a retried job waits its turn.
        let b = add(&board, 2)
        let c = add(&board, 3)
        #expect(c.phase == .queued)
        board.apply(.failed("No"), to: b.id, now: 2)
        #expect(board.promote().map(\.id) == [c.id])
        #expect(board.retry(b.id)?.phase == .queued)
        // Only a failed job retries.
        #expect(board.retry(c.id) == nil)
    }

    @Test func dismissRemovesEndedAndQueuedJobsButNotRunningOnes() {
        var board = ConversionBoard()
        let a = add(&board, 1), b = add(&board, 2), c = add(&board, 3)
        board.dismiss(a.id)
        #expect(board.jobs.contains { $0.id == a.id })
        board.dismiss(c.id)
        #expect(!board.jobs.contains { $0.id == c.id })
        board.apply(.failed("No"), to: b.id, now: 1)
        board.dismiss(b.id)
        #expect(!board.jobs.contains { $0.id == b.id })
    }

    @Test func aFinishedJobLeavesAfterItsTime() {
        var board = ConversionBoard()
        let job = add(&board, 1)
        board.apply(.done(folder.appendingPathComponent("x.jpg")), to: job.id, now: 10)
        board.expire(now: 10 + ConversionBoard.finishedStays - 1)
        #expect(board.jobs.count == 1)
        board.expire(now: 10 + ConversionBoard.finishedStays)
        #expect(board.jobs.isEmpty)
    }

    @Test func aNoteStaysOnADoneJob() {
        var board = ConversionBoard()
        let job = add(&board, 1)
        board.apply(.done(folder.appendingPathComponent("x.jpg")), to: job.id, now: 1)
        board.setNote(job.id, ConversionCenter.notOnShelf)
        #expect(board.jobs.first?.note == "Saved; couldn't add to Shelf")
    }
}
