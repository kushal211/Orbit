import Foundation

/// Small downloads over https only, with no cookies, no cache on disk and a size limit.
final class Web: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = Web()
    static let limit = 12_000_000
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10; c.timeoutIntervalForResource = 25
        c.httpMaximumConnectionsPerHost = 2; c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never; c.waitsForConnectivity = false
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh) Orbit/1.0"]
        return URLSession(configuration: c)
    }()

    func get(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: self)
        guard let r = response as? HTTPURLResponse, r.statusCode == 200, r.url?.scheme?.lowercased() == "https" else { throw URLError(.badServerResponse) }
        guard r.expectedContentLength <= Int64(Self.limit) else { throw URLError(.dataLengthExceedsMaximum) }
        var out = Data()
        for try await b in bytes {
            out.append(b)
            if out.count > Self.limit { throw URLError(.dataLengthExceedsMaximum) }
        }
        return out
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme?.lowercased() == "https" ? request : nil
    }
}
