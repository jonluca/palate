import Foundation

/// Each import gets a private in-memory cookie jar. Same-origin redirects may rotate its
/// cookies; neither credentials nor confirmation links enter URLSession's shared stores.
final class ReservationHTTP: NSObject, URLSessionTaskDelegate, Sendable {
  let provider: ReservationProvider
  private let session: URLSession

  init(
    provider: ReservationProvider, cookies: [HTTPCookie],
    configuration: URLSessionConfiguration = .ephemeral
  ) {
    self.provider = provider
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 25
    for cookie in cookies {
      let domain = cookie.domain.lowercased().trimmingCharacters(
        in: CharacterSet(charactersIn: "."))
      let host = provider.account.host ?? ""
      guard host == domain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + domain)) else {
        continue
      }
      configuration.httpCookieStorage?.setCookie(cookie)
    }
    session = URLSession(configuration: configuration)
  }

  deinit { session.invalidateAndCancel() }

  func data(_ request: URLRequest) async throws -> (Data, Int) {
    guard let url = request.url, provider.accepts(url), url.user == nil, url.password == nil else {
      throw StorageError("Return to your \(provider.rawValue) account.")
    }
    try Task.checkCancellation()
    do {
      let (data, response) = try await session.data(for: request, delegate: self)
      guard let http = response as? HTTPURLResponse, let final = http.url, provider.accepts(final)
      else {
        throw StorageError("Return to your \(provider.rawValue) account.")
      }
      if [401, 403, 429].contains(http.statusCode) || (300..<400).contains(http.statusCode) {
        throw Self.signIn(provider)
      }
      return (data, http.statusCode)
    } catch is URLError {
      try Task.checkCancellation()
      throw StorageError(
        "Could not reach \(provider.rawValue). Check your connection and try again.")
    }
  }

  static func signIn(_ provider: ReservationProvider) -> StorageError {
    StorageError(
      "Open your \(provider.rawValue) account, complete any sign-in or verification shown there, and try again."
    )
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    let allowed =
      request.url.map { provider.accepts($0) && $0.user == nil && $0.password == nil } ?? false
    completionHandler(allowed ? request : nil)
  }
}
