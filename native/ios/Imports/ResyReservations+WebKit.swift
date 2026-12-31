import WebKit

extension ResyReservations {
  @MainActor static func read(_ webView: WKWebView, progress: (Int, Int) -> Void) async throws
    -> [ProviderBooking]
  {
    func checkAccount() throws {
      try Task.checkCancellation()
      guard ReservationProvider.resy.isAccount(webView.url) else { throw ReservationHTTP.signIn(.resy) }
    }

    // Observe card counts in the isolated content world, including fixed-height pages.
    // Only the origin-checked archive below supplies reservation fields.
    func status(after count: Int, scrollToEnd: Bool) async throws -> Page? {
      // Cancellation must release the import even when WebKit suspends an offscreen page.
      let (pages, sender) = AsyncStream<Page>.makeStream()
      webView.callAsyncJavaScript(
        """
        const target = new URL(account);
        const afterLayout = callback => requestAnimationFrame(() => requestAnimationFrame(callback));
        function read() {
          if (location.origin !== target.origin || location.pathname.replace(/\\/$/, '') !== target.pathname) return null;
          const past = document.querySelector('.AccountReservations__past');
          if (!past) return null;
          const count = past.querySelectorAll('.AccountReservationCard').length;
          const loading = !!past.querySelector('.AccountPage__loader')
            || (!count && !past.querySelector('.AccountReservations__no-reservations'));
          return {count, loading};
        }
        if (advance) {
          const page = read();
          if (!page) return null;
          if (page.count === previous) {
            const bottom = document.scrollingElement.scrollHeight - window.innerHeight;
            if (bottom < 1) return null;
            if (window.scrollY >= bottom - 2) {
              window.scrollTo(0, Math.max(0, bottom - 32));
              await new Promise(afterLayout);
            }
            if (read()?.count === previous) window.scrollTo(0, bottom);
          }
        }
        return new Promise(resolve => {
          const observer = new MutationObserver(check);
          const timer = setTimeout(finish, 500);
          function finish() {
            observer.disconnect();
            clearTimeout(timer);
            resolve(read());
          }
          function check() {
            const page = read();
            if (!page || (!page.loading && (!previous || page.count !== previous))) {
              observer.disconnect();
              afterLayout(finish);
            }
          }
          observer.observe(document.documentElement, {subtree:true, childList:true, attributeFilter:['class']});
          check();
        });
        """,
        arguments: [
          "account": ReservationProvider.resy.account.absoluteString,
          "previous": count, "advance": scrollToEnd,
        ],
        in: nil, in: .defaultClient
      ) { response in
        defer { sender.finish() }
        guard case .success(let value) = response, let status = value as? [String: NSNumber],
              let count = status["count"]?.intValue, count >= 0,
              let loading = status["loading"]?.boolValue else { return }
        sender.yield(Page(bookings: [], count: count, loading: loading))
      }
      var iterator = pages.makeAsyncIterator()
      let state = await iterator.next()
      try checkAccount()
      return state
    }

    func snapshot(skipping: Int) async throws -> Page {
      try checkAccount()
      let data: Data = try await withCheckedThrowingContinuation { continuation in
        webView.createWebArchiveData { continuation.resume(with: $0) }
      }
      return try await Task.detached(priority: .userInitiated) {
        struct Archive: Decodable {
          let WebMainResource: Resource
          struct Resource: Decodable {
            let WebResourceURL: String
            let WebResourceData: Data
          }
        }
        let resource = try PropertyListDecoder().decode(Archive.self, from: data).WebMainResource
        guard ReservationProvider.resy.isAccount(URL(string: resource.WebResourceURL)) else {
          throw ReservationHTTP.signIn(.resy)
        }
        return try Self.page(html: resource.WebResourceData, skipping: skipping)
      }.value
    }
    let scroll = webView.scrollView
    func scrollToEnd() async throws {
      var bottom: CGFloat {
        scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
      }
      if scroll.contentOffset.y >= bottom - 2 {
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, bottom - 32)), animated: false)
        try await Task.sleep(for: .milliseconds(80))
      }
      guard bottom > 0 else {
        throw StorageError("Wait for Resy’s past reservations to finish displaying, then try again.")
      }
      scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }
    let originalOffset = scroll.contentOffset
    defer { scroll.setContentOffset(originalOffset, animated: false) }
    var bookings = [ProviderBooking]()
    var page = try await snapshot(skipping: 0)
    let initialCount = page.count
    var previous = 0
    var started = ContinuousClock.now
    while true {
      try checkAccount()
      guard page.count >= max(initialCount, previous) else {
        throw StorageError("Resy’s reservation history changed. Please try again.")
      }
      let advance = !page.loading && (previous == 0 || page.count > previous)
      if advance {
        bookings.append(contentsOf: page.bookings)
        previous = page.count
        progress(previous, previous - bookings.count)
        guard previous > 0 && previous.isMultiple(of: 10) else { return bookings }
        started = .now
      } else {
        let elapsed = started.duration(to: .now)
        // Full pages have no explicit end marker. Allow a silent delay before the next loader.
        if !page.loading && elapsed >= .milliseconds(2500) { return bookings }
        guard elapsed < .seconds(20) else {
          throw StorageError("Resy did not finish loading the next page. Please try again.")
        }
      }

      let state = try await status(after: previous, scrollToEnd: advance)
      if let state, state.loading || (previous > 0 && state.count == previous) {
        page = state
        continue
      }
      if state == nil {
        // With the status probe unavailable, poll the validated archive at a bounded rate.
        if advance { try await scrollToEnd() }
        try await Task.sleep(for: .milliseconds(350))
      }
      page = try await snapshot(skipping: previous)
    }
  }
}
