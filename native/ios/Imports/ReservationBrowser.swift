import SwiftUI
import WebKit

@MainActor enum ProviderSessionMigration {
  // The previous WebView shared cookies with Foundation in addition to persistent WebKit.
  // Fill only missing first-party cookies once, so a newer session or sign-out wins.
  static func restore(for provider: ReservationProvider, in dataStore: WKWebsiteDataStore) async {
    let marker = "palateMigratedProviderCookies." + provider.source
    guard !UserDefaults.standard.bool(forKey: marker), let host = provider.account.host else {
      return
    }
    let providerDomain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { cookie in
      let domain = cookie.domain.lowercased().trimmingCharacters(
        in: CharacterSet(charactersIn: "."))
      return (domain == providerDomain || domain.hasSuffix("." + providerDomain))
        && (cookie.expiresDate.map { $0 > .now } ?? true)
    }
    if !cookies.isEmpty {
      struct CookieKey: Hashable {
        let name, domain, path: String
        init(_ cookie: HTTPCookie) {
          name = cookie.name
          domain = cookie.domain.lowercased().trimmingCharacters(
            in: CharacterSet(charactersIn: "."))
          path = cookie.path
        }
      }
      let store = dataStore.httpCookieStore
      let existing = Set(await store.allCookies().map(CookieKey.init))
      for cookie in cookies where !existing.contains(CookieKey(cookie)) {
        await store.setCookie(cookie)
      }
    }
    UserDefaults.standard.set(true, forKey: marker)
  }

}

@MainActor @Observable final class ReservationBrowser: NSObject, WKNavigationDelegate, WKUIDelegate
{
  let provider: ReservationProvider
  let webView: WKWebView
  private(set) var onProvider = false

  init(provider: ReservationProvider) {
    self.provider = provider
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    Task { [weak self] in
      guard let self else { return }
      await ProviderSessionMigration.restore(
        for: provider, in: self.webView.configuration.websiteDataStore)
      self.webView.load(URLRequest(url: provider.account))
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    if action.targetFrame?.isMainFrame != false {
      guard let url = action.request.url, provider.accepts(url, signIn: true) else {
        decisionHandler(.cancel)
        return
      }
      onProvider = provider.accepts(url)
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url, provider.accepts(url, signIn: true) {
      webView.load(navigationAction.request)
    }
    return nil
  }

  func read() async throws -> [ProviderBooking] {
    guard let address = webView.url, provider.accepts(address) else {
      throw ReservationHTTP.signIn(provider)
    }
    switch provider {
    case .resy: return try await ResyReservations.read(webView)
    case .tock, .openTable:
      let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
      let http = ReservationHTTP(provider: provider, cookies: cookies)
      return provider == .tock
        ? try await TockReservations.read(with: http)
        : try await OpenTableReservations.read(with: http)
    }
  }
}
