import Foundation

/// Who started a conversion: files dropped on Convert, or copies already on the shelf.
enum ConversionOrigin: Equatable, Sendable {
    /// Files dropped straight on Convert: they have a real location.
    case dropped
    /// Copies already on the shelf: they have no original location.
    case shelf
}

/// What a running conversion reports, in order; the last one is terminal.
enum ConversionEvent: Equatable, Sendable {
    /// Waiting for an app to open or for a permission.
    case waiting(String)
    /// Converting; a fraction only when it can be measured.
    case processing(Double?)
    case validating
    /// A Compress result is this many bytes smaller than its original.
    case saved(Int64)
    case publishing
    case done(URL)
    case failed(String)
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .done, .failed, .cancelled: true
        default: false
        }
    }
}

/// One conversion: its own id and owner, whatever the screen shows.
struct ConversionJob: Identifiable, Equatable {
    enum Phase: Equatable {
        /// Waiting while `ConversionBoard.maxRunning` jobs run.
        case queued
        case waiting(String)
        case processing(Double?)
        case validating
        case publishing
        case done(URL)
        case failed(String)
        case cancelled
    }

    let id: UUID
    let owner: ConversionOrigin
    /// In selection order.
    let inputs: [URL]
    let action: ConvertAction
    /// The folder the result is published into.
    let destination: URL
    var phase: Phase
    /// Enqueue order; the queue runs the lowest.
    var sequence: Int
    /// When it ended, on the shell clock.
    var ended: TimeInterval?
    /// A line under a finished job ("Saved; couldn't add to Shelf").
    var note: String?
    /// What a Compress saved, from the written bytes.
    var savedBytes: Int64?

    var isQueued: Bool { phase == .queued }

    /// Holding one of the running slots.
    var isRunning: Bool {
        switch phase {
        case .waiting, .processing, .validating, .publishing: true
        default: false
        }
    }

    var result: URL? { if case let .done(url) = phase { url } else { nil } }

    var failure: String? { if case let .failed(reason) = phase { reason } else { nil } }

    /// The card's title: the input's name, "+ N more" for a multi-file job.
    var name: String {
        let first = inputs.first?.lastPathComponent ?? ""
        return inputs.count > 1 ? "\(first) + \(inputs.count - 1) more" : first
    }
}

/// The conversion jobs and their state machine, as `DownloadBoard` is for downloads: up to
/// `maxRunning` run at once and the rest wait queued (oldest first); events reach their own
/// job by id and only while it runs, so an event after done, failed or cancelled changes
/// nothing; a failure stays until dismissed or retried; a finished job leaves after
/// `finishedStays`; a cancelled one leaves at once. Newest first.
struct ConversionBoard: Equatable {
    static let maxRunning = 2
    static let maxCards = 6
    static let finishedStays: TimeInterval = 120

    private(set) var jobs: [ConversionJob] = []
    private var nextSequence = 0

    var running: [ConversionJob] { jobs.filter(\.isRunning) }

    private var hasRoom: Bool { jobs.count(where: \.isRunning) < Self.maxRunning }

    private var startPhase: ConversionJob.Phase { hasRoom ? .processing(nil) : .queued }

    /// A new job, running when a slot is free, else queued.
    mutating func add(_ inputs: [URL], action: ConvertAction, destination: URL, owner: ConversionOrigin) -> ConversionJob {
        let job = ConversionJob(
            id: UUID(), owner: owner, inputs: inputs, action: action, destination: destination,
            phase: startPhase, sequence: takeSequence()
        )
        jobs.insert(job, at: 0)
        trim()
        return job
    }

    /// Queued jobs that may run now, in enqueue order; each is marked running.
    mutating func promote() -> [ConversionJob] {
        var started: [ConversionJob] = []
        while hasRoom, let index = jobs.indices.filter({ jobs[$0].isQueued }).min(by: { jobs[$0].sequence < jobs[$1].sequence }) {
            jobs[index].phase = .processing(nil)
            started.append(jobs[index])
        }
        return started
    }

    /// Applies a running job's event; true when it ended the job.
    @discardableResult
    mutating func apply(_ event: ConversionEvent, to id: UUID, now: TimeInterval) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.isRunning }) else { return false }
        switch event {
        case let .waiting(reason): jobs[index].phase = .waiting(reason)
        case let .processing(fraction): jobs[index].phase = .processing(fraction)
        case .validating: jobs[index].phase = .validating
        case let .saved(bytes): jobs[index].savedBytes = bytes
        case .publishing: jobs[index].phase = .publishing
        case let .done(url):
            jobs[index].phase = .done(url)
            jobs[index].ended = now
        case let .failed(reason):
            jobs[index].phase = .failed(reason)
            jobs[index].ended = now
        case .cancelled:
            jobs.remove(at: index)
        }
        return event.isTerminal
    }

    /// Runs a failed job again (or queues it); nil when it did not fail.
    mutating func retry(_ id: UUID) -> ConversionJob? {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.failure != nil }) else { return nil }
        var job = jobs.remove(at: index)
        job.phase = startPhase
        job.ended = nil
        job.note = nil
        job.savedBytes = nil
        job.sequence = takeSequence()
        jobs.insert(job, at: 0)
        return job
    }

    /// Removes an ended or queued job; a running one is cancelled instead.
    mutating func dismiss(_ id: UUID) {
        jobs.removeAll { $0.id == id && !$0.isRunning }
    }

    mutating func setNote(_ id: UUID, _ note: String?) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].note = note
    }

    /// Drops finished jobs older than `finishedStays`.
    mutating func expire(now: TimeInterval) {
        jobs.removeAll { job in
            guard job.result != nil, let ended = job.ended else { return false }
            return now - ended >= Self.finishedStays
        }
    }

    private mutating func takeSequence() -> Int {
        nextSequence += 1
        return nextSequence
    }

    /// Past `maxCards` the oldest ended job leaves; never a running or queued one.
    private mutating func trim() {
        while jobs.count > Self.maxCards, let last = jobs.lastIndex(where: { $0.result != nil || $0.failure != nil }) {
            jobs.remove(at: last)
        }
    }
}
