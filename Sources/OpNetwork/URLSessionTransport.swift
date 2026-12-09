import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import OpCore

public enum TransportError: Error, Sendable, Hashable {
    case notHTTP
    case fileWrite(String)
}

/// URLSession transport: ephemeral configuration (no cookies, cache or stored credentials) and
/// redirects returned to the gate instead of being followed. Only NetworkGate should hold one.
public final class URLSessionTransport: NetworkTransport, @unchecked Sendable {
    let configuration: URLSessionConfiguration

    public init(timeout: TimeInterval = 60) {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = timeout
        configuration = c
    }

    static func urlRequest(_ r: NetworkRequest) -> URLRequest {
        var u = URLRequest(url: r.url)
        u.httpMethod = r.method.rawValue
        u.httpBody = r.body
        for (k, v) in r.headers { u.setValue(v, forHTTPHeaderField: k) }
        if let range = r.range { u.setValue(range, forHTTPHeaderField: "Range") }
        if let timeout = r.timeout { u.timeoutInterval = timeout }
        u.setValue("Sevo", forHTTPHeaderField: "User-Agent")
        return u
    }

    static func headers(_ response: HTTPURLResponse) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            if let k = k as? String { out[k] = "\(v)" }
        }
        return out
    }

    public func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        let task = TaskDelegate(file: nil, progress: { _ in })
        return try await task.run(Self.urlRequest(request), configuration: configuration)
    }

    public func download(_ request: NetworkRequest, to file: URL,
                         progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse {
        let task = TaskDelegate(file: file, progress: progress)
        return try await task.run(Self.urlRequest(request), configuration: configuration)
    }
}

/// One request: collects the body in memory, or streams it to a file. Its own session, so the
/// delegate sees only this task; the session is invalidated when the task ends.
final class TaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let file: URL?
    let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NetworkResponse, Error>?
    private var response: HTTPURLResponse?
    private var body = Data()
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var writeError: String?

    init(file: URL?, progress: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.progress = progress
    }

    private var task: URLSessionDataTask?
    private var cancelled = false

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> NetworkResponse {
        // Cancelling the Swift task cancels the transfer, so a long model generation stops when
        // the user cancels the Sevo task (the server sees the connection close).
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<NetworkResponse, Error>) in
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                let dataTask = session.dataTask(with: request)
                lock.lock(); continuation = c; task = dataTask; let wasCancelled = cancelled; lock.unlock()
                dataTask.resume()
                session.finishTasksAndInvalidate()
                if wasCancelled { dataTask.cancel() }
            }
        } onCancel: {
            lock.lock(); cancelled = true; let t = task; lock.unlock()
            t?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)  // the gate follows redirects after checking policy
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        self.response = response as? HTTPURLResponse
        if let file, let http = self.response, http.statusCode == 200 || http.statusCode == 206 {
            do {
                if !FileManager.default.fileExists(atPath: file.path) || http.statusCode == 200 {
                    FileManager.default.createFile(atPath: file.path, contents: nil)
                }
                let h = try FileHandle(forWritingTo: file)
                if http.statusCode == 200 { try h.truncate(atOffset: 0) } else { try h.seekToEnd() }
                handle = h
            } catch {
                writeError = "\(error)"
            }
        }
        let disposition: URLSession.ResponseDisposition = writeError == nil ? .allow : .cancel
        lock.unlock()
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if file == nil {
            body.append(data)
            lock.unlock()
            return
        }
        guard let handle else { lock.unlock(); return }  // non-2xx body on a download: discarded
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
        } catch {
            writeError = "\(error)"
            dataTask.cancel()
        }
        let n = written
        lock.unlock()
        progress(n)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        try? handle?.close()
        handle = nil
        let c = continuation
        continuation = nil
        let result: Result<NetworkResponse, Error>
        if let writeError {
            result = .failure(TransportError.fileWrite(writeError))
        } else if let error {
            result = .failure(error)
        } else if let http = response {
            result = .success(NetworkResponse(status: http.statusCode, headers: URLSessionTransport.headers(http), body: body))
        } else {
            result = .failure(TransportError.notHTTP)
        }
        lock.unlock()
        c?.resume(with: result)
    }
}

extension NetworkGate {
    /// The app's gate over the real transport. Apps create the gate here so that no file outside
    /// OpNetwork names a network API (scripts/network_lint.sh).
    public static func live(policy: NetworkPolicy, log: any NetworkLogSink) -> NetworkGate {
        NetworkGate(policy: policy, transport: URLSessionTransport(), log: log, hostResolver: liveResolver)
    }

    /// System name resolution (mDNS `.local` names included), off the caller's thread.
    public static let liveResolver: @Sendable (String) async -> [String] = { name in
        await Task.detached { Host(name: name).addresses }.value
    }
}
