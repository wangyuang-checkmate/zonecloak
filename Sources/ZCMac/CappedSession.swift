import Foundation

/// HTTPS GETs that take no more from the network than their caller allows, and go nowhere their
/// caller did not name.
///
/// `URLSession`'s completion-handler tasks collect the whole body in memory before anyone sees a
/// byte of it, and follow any redirect. Both are left to the other side then: a service (or
/// whoever answers in its place) decides how much this process holds, and which host is asked
/// next. Here the body is counted as it arrives and the transfer is cut at the first byte past
/// the cap; a redirect is followed only to an address the caller's rule allows, and only over
/// HTTPS; anything but a plain 200 is a failure.
public final class CappedSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case timeout
        /// Not delivered: no network, no route, no such host, a TLS failure, a cancelled transfer.
        case unreachable
        /// The final answer's status was not 200.
        case http(Int)
        /// The body is, or says it will be, larger than the cap.
        case tooLarge
        /// A redirect to an address the caller's rule does not allow (or not over HTTPS).
        case redirectRefused
        /// The file the body was to go into could not be written.
        case file
    }

    /// One transfer. Touched only on the session's delegate queue (serial), after it was filed.
    private final class Job {
        let cap: Int
        let file: FileHandle?
        let redirect: (URL) -> Bool
        let done: (Result<Data, Failure>) -> Void
        var data = Data()
        var received = 0
        var failure: Failure?

        init(cap: Int, file: FileHandle?, redirect: @escaping (URL) -> Bool, done: @escaping (Result<Data, Failure>) -> Void) {
            self.cap = cap
            self.file = file
            self.redirect = redirect
            self.done = done
        }
    }

    private let configuration: URLSessionConfiguration
    private lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]

    public init(configuration: URLSessionConfiguration) {
        self.configuration = configuration
        super.init()
    }

    /// One GET. `completion` runs once, on the session's own queue: the body (empty when it went
    /// into `file`), or why there is none. At most `cap` bytes are taken, and what was written to
    /// `file` before a failure is the caller's to throw away. `redirect` is asked about every
    /// address a redirect names; without one, no redirect is followed.
    public func get(_ url: URL, cap: Int, into file: FileHandle? = nil, redirect: @escaping (URL) -> Bool = { _ in false },
                    completion: @escaping (Result<Data, Failure>) -> Void) {
        guard url.scheme == "https", cap > 0 else { return completion(.failure(.unreachable)) }
        let task = session.dataTask(with: url)
        lock.lock()
        jobs[task.taskIdentifier] = Job(cap: cap, file: file, redirect: redirect, done: completion)
        lock.unlock()
        task.resume()
    }

    /// Lets the session go (it holds this object until then). Transfers under way finish.
    public func invalidate() {
        session.finishTasksAndInvalidate()
    }

    private func filed(_ task: URLSessionTask) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        return jobs[task.taskIdentifier]
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let found = filed(task)
        guard let job = found, let target = request.url, target.scheme == "https", job.redirect(target) else {
            if let refused = found, refused.failure == nil { refused.failure = .redirectRefused }
            // Not followed: the redirect's own answer becomes the final one, and is refused below.
            return completionHandler(nil)
        }
        completionHandler(request)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let job = filed(dataTask) else { return completionHandler(.cancel) }
        if job.failure == nil {
            if let http = response as? HTTPURLResponse {
                if http.statusCode != 200 { job.failure = .http(http.statusCode) }
            } else {
                job.failure = .unreachable
            }
        }
        // What the answer says about its length is only a reason to stop early; the count below
        // is what holds.
        if job.failure == nil, response.expectedContentLength > Int64(job.cap) { job.failure = .tooLarge }
        completionHandler(job.failure == nil ? .allow : .cancel)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = filed(dataTask), job.failure == nil else { return }
        job.received += data.count
        guard job.received <= job.cap else {
            job.failure = .tooLarge
            return dataTask.cancel()
        }
        guard let file = job.file else { return job.data.append(data) }
        do {
            try file.write(contentsOf: data)
        } catch {
            job.failure = .file
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job = job else { return }
        if let failure = job.failure {
            job.done(.failure(failure))
        } else if let error = error as? URLError {
            job.done(.failure(error.code == .timedOut ? .timeout : .unreachable))
        } else if error != nil {
            job.done(.failure(.unreachable))
        } else {
            job.done(.success(job.data))
        }
    }
}
