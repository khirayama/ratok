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
}

final class AccountSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
