import OrbitCore
import Foundation

/// Measures the connection with a few parallel transfers and stops after a fixed time or amount of data.
struct SpeedTest: Sendable {
    let server: URL
    var seconds = 8.0, downloadChunk = 25_000_000, uploadChunk = 10_000_000, downloadLimit: Int64 = 400_000_000, uploadLimit: Int64 = 150_000_000

    func run() async throws -> SpeedTestResult {
        let latency = try await latencyMs()
        let down = try await Transfer(limit: downloadLimit).run(seconds: seconds, requests: { downURL(downloadChunk) }, body: nil)
        try Task.checkCancellation()
        var post = URLRequest(url: server.appending(path: "__up"))
        post.httpMethod = "POST"; post.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let request = post, body = Data(count: uploadChunk)
        // The download figure is still useful when only the upload fails.
        var up: Double?
        do { up = try await Transfer(limit: uploadLimit).run(seconds: seconds, requests: { request }, body: body) }
        catch { try Task.checkCancellation() }
        return SpeedTestResult(downloadMbps: down, uploadMbps: up, latencyMs: latency)
    }

    private func downURL(_ bytes: Int) -> URLRequest {
        URLRequest(url: server.appending(path: "__down").appending(queryItems: [URLQueryItem(name: "bytes", value: "\(bytes)")]))
    }

    private func latencyMs() async throws -> Double? {
        let session = URLSession(configuration: Transfer.configuration)
        defer { session.invalidateAndCancel() }
        var times: [Double] = []
        do {
            // The first request also opens the connection, so it is left out.
            for i in 0..<6 {
                let t = ProcessSampler.now()
                let (_, r) = try await session.data(for: downURL(0))
                guard let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw Transfer.failure((r as? HTTPURLResponse)?.statusCode) }
                if i > 0 { times.append((ProcessSampler.now() - t) * 1000) }
            }
        } catch let e as SystemMonitor.MonitorError { throw e }
        catch { try Task.checkCancellation(); throw SystemMonitor.MonitorError.speedTestUnavailable(error.localizedDescription) }
        return times.sorted()[times.count / 2]
    }
}

private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData; c.timeoutIntervalForRequest = 10
        c.httpMaximumConnectionsPerHost = 4; c.httpCookieStorage = nil; c.urlCache = nil
        return c
    }
    static func failure(_ status: Int?) -> SystemMonitor.MonitorError {
        .speedTestUnavailable(status == 429 ? "The test server is busy. Try again in a few minutes." : "The test server gave an unexpected answer.")
    }

    private let lock = NSLock(), limit: Int64
    private var bytes: Int64 = 0, started: Double?, warm: (time: Double, bytes: Int64)?, last = 0.0
    private var finished = false, problem: Error?
    private var session: URLSession?, continuation: CheckedContinuation<Void, Never>?
    private var make: (() -> URLRequest)?, body: Data?

    init(limit: Int64) { self.limit = limit }

    /// Megabits per second, without the first second while the connection speeds up.
    func run(seconds: Double, requests: @escaping () -> URLRequest, body: Data?) async throws -> Double {
        make = requests; self.body = body
        let s = URLSession(configuration: Self.configuration, delegate: self, delegateQueue: nil)
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                lock.lock()
                if finished { lock.unlock(); c.resume(); return }
                session = s; continuation = c
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in self?.finish() }
                for _ in 0..<4 { start() }
            }
        } onCancel: { finish() }
        s.invalidateAndCancel()
        try Task.checkCancellation()
        return try lock.withLock { try rate() }
    }

    private func rate() throws -> Double {
        guard let started, bytes > 0 else {
            throw (problem as? SystemMonitor.MonitorError) ?? .speedTestUnavailable(problem?.localizedDescription ?? "No data arrived.")
        }
        // Use the warmed-up part only when it is long enough to be steady.
        let base = warm.flatMap { last - $0.time > 0.5 ? $0 : nil } ?? (time: started, bytes: 0)
        return Double(bytes - base.bytes) * 8 / max(last - base.time, 0.001) / 1e6
    }

    private func start() {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let session, let make else { return }
        if started == nil { started = ProcessSampler.now() }
        (body.map { session.uploadTask(with: make(), from: $0) } ?? session.dataTask(with: make())).resume()
    }

    private func finish(_ error: Error? = nil) {
        lock.lock()
        if !finished { finished = true; problem = error }
        let c = continuation; continuation = nil
        lock.unlock()
        c?.resume()
    }

    private func count(_ n: Int64) {
        lock.lock()
        guard !finished, let started else { lock.unlock(); return }
        let now = ProcessSampler.now()
        bytes += n; last = now
        if warm == nil, now - started >= 1 { warm = (now, bytes) }
        let full = bytes >= limit
        lock.unlock()
        if full { finish() }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (r as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else { completionHandler(.cancel); finish(Self.failure(status)); return }
        completionHandler(.allow)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { if body == nil { count(Int64(data.count)) } }
    func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData n: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { count(n) }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(error) } else { start() }
    }
}
