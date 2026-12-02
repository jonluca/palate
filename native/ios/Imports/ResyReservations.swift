import Foundation
import WebKit

enum ResyReservations {
  struct Page: Sendable {
    let bookings: [ProviderBooking]
    let count: Int
    let loading: Bool
  }

  static func page(html: Data, skipping: Int) throws -> Page {
    let doc = try ReservationHTML(html)
    func hasClass(_ name: String) -> String {
      "contains(concat(' ',normalize-space(@class),' '),' \(name) ')"
    }
    guard let past = doc.nodes("//*[" + hasClass("AccountReservations__past") + "]").first else {
      throw ReservationHTTP.signIn(.resy)
    }
    let cards = doc.nodes(".//*[" + hasClass("AccountReservationCard") + "]", at: past)
    // The past section can mount before its cards, spinner, or explicit empty state.
    let loading =
      !doc.nodes(".//*[" + hasClass("AccountPage__loader") + "]", at: past).isEmpty
      || (cards.isEmpty
        && doc.nodes(".//*[" + hasClass("AccountReservations__no-reservations") + "]", at: past)
          .isEmpty)
    let rows = cards.dropFirst(skipping).compactMap { card -> ProviderBooking? in
      guard
        let name = doc.text(
          doc.nodes(".//*[" + hasClass("ReservationSummary__title") + "]", at: card).first),
        let text = doc.text(
          doc.nodes(".//*[" + hasClass("ReservationSummary__time-slot") + "]", at: card).first),
        let (date, local) = ReservationFields.wallDate(
          text, patterns: ["EEE, MMM d, yyyy h:mm a", "EEEE, MMMM d, yyyy h:mm a"])
      else { return nil }
      let seats = doc.nodes(".//text()", at: card).lazy.compactMap { node in
        ReservationFields.captures(#"\b(\d+)\s+(?:guests?\b|people\b|x\s)"#, doc.text(node) ?? "")
          .flatMap { Int($0[1]) }
      }.first
      let source = ReservationFields.hash(name + ":" + local + ":" + (seats.map(String.init) ?? ""))
      return ReservationFields.booking(
        provider: .resy, name: name, sourceID: source,
        venueID: ReservationFields.hash(name), date: date, seats: seats, localStart: local)
    }
    return Page(bookings: rows, count: cards.count, loading: loading)
  }

  /// Geometry changes wake pagination when WebKit lays out new cards. The timeout also
  /// handles fixed-height pages and DOM changes that don't move the scroll view.
  @MainActor private final class LayoutSignal {
    private var observation: NSKeyValueObservation?
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var generation = 0

    init(_ scroll: UIScrollView) {
      observation = scroll.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
        guard change.oldValue != change.newValue else { return }
        Task { @MainActor [weak self] in
          self?.generation &+= 1
          self?.wake()
        }
      }
    }

    private func wake() {
      let continuation = waiting
      waiting = nil
      continuation?.resume()
    }

    func wait(since seen: Int, until deadline: ContinuousClock.Instant) async throws {
      try Task.checkCancellation()
      guard seen == generation, ContinuousClock.now < deadline else { return }
      let timeout = Task {
        try await Task.sleep(until: deadline, clock: .continuous)
        wake()
      }
      defer { timeout.cancel() }
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          waiting = continuation
          if Task.isCancelled { wake() }
        }
      } onCancel: {
        Task { @MainActor in self.wake() }
      }
      try Task.checkCancellation()
    }
  }

  @MainActor static func read(_ webView: WKWebView, progress: (Int, Int) -> Void) async throws
    -> [ProviderBooking]
  {
    func checkAccount() throws {
      try Task.checkCancellation()
      guard let url = webView.url, ReservationProvider.resy.accepts(url),
        url.path == ReservationProvider.resy.account.path
      else { throw ReservationHTTP.signIn(.resy) }
    }

    // The account page already uses an isolated content world for sign-in readiness.
    // Inspect only rendered status here; all reservation content and identities are still
    // parsed from the validated WebKit archive in Swift.
    func status() async throws -> Page? {
      try checkAccount()
      return await withCheckedContinuation { continuation in
        webView.callAsyncJavaScript(
          """
          const target = new URL(account);
          if (location.origin !== target.origin || location.pathname !== target.pathname) return null;
          const past = document.querySelector('.AccountReservations__past');
          if (!past) return null;
          const count = past.querySelectorAll('.AccountReservationCard').length;
          const loading = !!past.querySelector('.AccountPage__loader')
            || (count === 0 && !past.querySelector('.AccountReservations__no-reservations'));
          return {count, loading};
          """, arguments: ["account": ReservationProvider.resy.account.absoluteString], in: nil,
          in: .defaultClient
        ) { response in
          guard case .success(let value) = response, let status = value as? [String: Any],
            let count = status["count"] as? Int, count >= 0,
            let loading = status["loading"] as? Bool
          else {
            continuation.resume(returning: nil)
            return
          }
          continuation.resume(returning: Page(bookings: [], count: count, loading: loading))
        }
      }
    }

    func snapshot(skipping: Int) async throws -> Page {
      try checkAccount()
      let data: Data = try await withCheckedThrowingContinuation { continuation in
        webView.createWebArchiveData { continuation.resume(with: $0) }
      }
      return try await Task.detached(priority: .userInitiated) {
        guard
          let snapshot = try PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any],
          let resource = snapshot["WebMainResource"] as? [String: Any],
          let address = resource["WebResourceURL"] as? String, let origin = URL(string: address),
          ReservationProvider.resy.accepts(origin),
          origin.path == ReservationProvider.resy.account.path,
          let html = resource["WebResourceData"] as? Data
        else { throw ReservationHTTP.signIn(.resy) }
        return try page(html: html, skipping: skipping)
      }.value
    }
    let scroll = webView.scrollView
    let originalOffset = scroll.contentOffset
    defer { scroll.setContentOffset(originalOffset, animated: false) }
    let layout = LayoutSignal(scroll)
    var seen = layout.generation
    var result = try await snapshot(skipping: 0)
    var bookings = result.bookings
    progress(result.count, result.count - bookings.count)
    while result.loading || (result.count > 0 && result.count.isMultiple(of: 10)) {
      try Task.checkCancellation()
      let previous = result.count
      if !result.loading {
        // WebKit may finish navigation one layout pass before the scroll view adopts the document size.
        for _ in 0..<12 where scroll.contentSize.height <= scroll.bounds.height {
          try await Task.sleep(for: .milliseconds(60))
        }
        guard scroll.bounds.height > 0, scroll.contentSize.height > scroll.bounds.height else {
          throw StorageError(
            "Wait for Resy’s past reservations to finish displaying, then try again.")
        }
        let bottom = max(
          -scroll.adjustedContentInset.top,
          scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        if scroll.contentOffset.y >= bottom - 2 {
          scroll.setContentOffset(
            CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, bottom - 32)), animated: false)
          try await Task.sleep(for: .milliseconds(80))
        }
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
      }
      let started = ContinuousClock.now
      let deadline = started.advanced(by: .seconds(20))
      // Scrolling may precede the provider's first DOM change by several hundred milliseconds.
      let quietUntil = started.advanced(by: .milliseconds(1500))
      var earliest = started.advanced(by: .milliseconds(75))
      var spacing = Duration.milliseconds(100)
      var retry = started.advanced(by: .milliseconds(350))
      repeat {
        try await layout.wait(since: seen, until: retry)
        // Coalesce WebKit layout passes and progressively throttle unrelated animations.
        try await Task.sleep(until: earliest, clock: .continuous)
        seen = layout.generation
        if let status = try await status(), status.loading || status.count <= previous {
          result = status
        } else {
          result = try await snapshot(skipping: previous)
        }
        try Task.checkCancellation()
        guard result.count >= previous else {
          throw StorageError("Resy’s reservation history changed. Please try again.")
        }
        let now = ContinuousClock.now
        if !result.loading && (result.count > previous || previous == 0 || now >= quietUntil) {
          break
        }
        guard now < deadline else {
          throw StorageError("Resy did not finish loading the next page. Please try again.")
        }
        earliest = now.advanced(by: spacing)
        spacing = min(.milliseconds(750), spacing * 2)
        let next = now.advanced(by: max(.milliseconds(350), spacing))
        retry = min(next, result.loading ? deadline : quietUntil)
      } while true
      if result.count == previous { break }
      bookings.append(contentsOf: result.bookings)
      progress(result.count, result.count - bookings.count)
    }
    return bookings
  }
}
