import Foundation

/// The live web for Pinterest: an ephemeral session that never sends or keeps cookies.
final class URLSessionPinterestHTTP: PinterestHTTP {
    /// A runaway file is stopped here (Pinterest's videos are tens of MB).
    static let maxBytes: Int64 = 1 << 30
    static let maxRedirects = 8
    /// The app's one client: one session for every lookup.
    static let shared = URLSessionPinterestHTTP()

    private let session: URLSession

    init() {
        session = URLSession(configuration: Self.configuration())
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func finalURL(following url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let stopper = RedirectStopper()
        let (_, response) = try await session.data(for: request, delegate: stopper)
        return stopper.pin ?? response.url ?? url
    }

    func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let run = DownloadRun(destination: file, progress: progress)
        let session = URLSession(configuration: Self.configuration(), delegate: run, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                run.begin(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Follows a short link's redirects until the next one names a pin, which is not loaded.
private final class RedirectStopper: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _pin: URL?
    private var hops = 0
    var pin: URL? { lock.withLock { _pin } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let next: URLRequest? = lock.withLock {
            hops += 1
            if let url = request.url, PinterestLink.pinID(of: url) != nil {
                _pin = url
                return nil
            }
            return hops <= URLSessionPinterestHTTP.maxRedirects ? request : nil
        }
        completionHandler(next)
    }
}

/// One file's download task: progress as bytes arrive, the body moved to `destination` on a
/// 2xx answer, `PinterestHTTPStatus` for any other.
private final class DownloadRun: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var outcome: Result<Void, any Error>?

    init(destination: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func begin(_ continuation: CheckedContinuation<Void, any Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > URLSessionPinterestHTTP.maxBytes {
            downloadTask.cancel()
            return
        }
        progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let result: Result<Void, any Error>
        if (200..<300).contains(status) {
            // The temporary file goes when this method returns: moved now.
            result = Result {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            }
        } else {
            result = .failure(PinterestHTTPStatus(code: status))
        }
        lock.withLock { outcome = result }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result) = lock.withLock { () -> (CheckedContinuation<Void, any Error>?, Result<Void, any Error>) in
            defer { self.continuation = nil }
            let result: Result<Void, any Error> = error.map { .failure($0) } ?? outcome ?? .failure(URLError(.badServerResponse))
            return (self.continuation, result)
        }
        continuation?.resume(with: result)
    }
}
