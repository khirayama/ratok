import Foundation

/// The ephemeral session used for account endpoints. It keeps responses out of the shared disk
/// cache, drops cookies and stored credentials, and refuses redirects so an authenticated request
/// cannot be forwarded to another host.
enum AccountSession {
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    static func make(configuration: URLSessionConfiguration = configuration()) -> URLSession {
        URLSession(configuration: configuration, delegate: AccountSessionDelegate(), delegateQueue: nil)
    }

    /// The account endpoints answer with a few hundred bytes; anything past this is not theirs.
    static let maximumResponseBytes = 1 << 20

    /// Reads the response body, refusing one longer than `limit` instead of holding it in memory.
    static func data(for request: URLRequest, session: URLSession,
                     limit: Int = maximumResponseBytes) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return (data, response)
    }
}

final class AccountSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
