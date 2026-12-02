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
  private(set) var showsSignedInHistory = false
  private(set) var historyPage = 0
  private(set) var loading = true
  private(set) var loadError: String?
  private(set) var capturedCount = 0
  private(set) var unreadableCount = 0
  private let historyStatus = HistoryStatus()

  // Observe rendered account controls. Only the Boolean crosses
  // the isolated content-world bridge, including after a single-page sign-in.
  private final class HistoryStatus: NSObject, WKScriptMessageHandler {
    weak var owner: ReservationBrowser?
    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard let owner, message.frameInfo.isMainFrame,
        let url = message.frameInfo.request.url, owner.provider.accepts(url),
        let ready = message.body as? Bool
      else { return }
      owner.showsSignedInHistory = ready
    }
  }

  init(provider: ReservationProvider) {
    self.provider = provider
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    let content = configuration.userContentController
    content.add(historyStatus, contentWorld: .defaultClient, name: "palateHistoryStatus")
    let control: String
    switch provider {
    case .resy:
      control = "!!document.querySelector('.AccountReservations__past')"
    case .openTable:
      control =
        "[...document.querySelectorAll('h2')].some(h => /^(past reservations|past invites)$/i.test(h.textContent.trim()))"
    case .tock:
      control =
        "[...document.querySelectorAll('h1,h2,h3,[role=heading]')].some(h => /past (reservations|bookings)|reservation history/i.test(h.textContent))"
    }
    let script = """
      (() => {
        if (location.hostname !== '\(provider.account.host!)') return;
        let previous;
        const check = () => {
          const ready = location.pathname.replace(/\\/$/, '') === '\(provider.account.path)' && (\(control));
          if (ready !== previous) {
            previous = ready;
            window.webkit.messageHandlers.palateHistoryStatus.postMessage(ready);
          }
        };
        new MutationObserver(check).observe(document.documentElement, {subtree:true, childList:true});
        check();
      })();
      """
    content.addUserScript(
      WKUserScript(
        source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    historyStatus.owner = self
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
      if !onProvider { showsSignedInHistory = false }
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

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    loading = true
    loadError = nil
    showsSignedInHistory = false
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    loading = false
    if let url = webView.url, provider.accepts(url), url.path == provider.account.path {
      historyPage &+= 1
    }
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    navigationFailed(error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    navigationFailed(error)
  }

  private func navigationFailed(_ error: Error) {
    if (error as NSError).code == NSURLErrorCancelled { return }
    loading = false
    loadError = error.localizedDescription
  }

  func read() async throws -> [ProviderBooking] {
    guard let address = webView.url, provider.accepts(address) else {
      throw ReservationHTTP.signIn(provider)
    }
    switch provider {
    case .resy:
      capturedCount = 0
      unreadableCount = 0
      return try await ResyReservations.read(webView) { captured, unreadable in
        self.capturedCount = captured
        self.unreadableCount = unreadable
      }
    case .tock, .openTable:
      let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
      let http = ReservationHTTP(provider: provider, cookies: cookies)
      return provider == .tock
        ? try await TockReservations.read(with: http)
        : try await OpenTableReservations.read(with: http)
    }
  }
}
