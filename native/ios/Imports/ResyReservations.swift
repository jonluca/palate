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
    let loading = !doc.nodes(".//*[" + hasClass("AccountPage__loader") + "]", at: past).isEmpty
    if cards.isEmpty && !loading
      && doc.nodes(".//*[" + hasClass("AccountReservations__no-reservations") + "]", at: past)
        .isEmpty
    {
      throw StorageError("Resy’s past reservations are still loading. Please try again.")
    }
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

  @MainActor static func read(_ webView: WKWebView, progress: (Int, Int) -> Void) async throws
    -> [ProviderBooking]
  {
    func snapshot(skipping: Int) async throws -> Page {
      try Task.checkCancellation()
      guard let url = webView.url, ReservationProvider.resy.accepts(url),
        url.path == ReservationProvider.resy.account.path
      else {
        throw ReservationHTTP.signIn(.resy)
      }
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
      let deadline = ContinuousClock.now.advanced(by: .seconds(20))
      repeat {
        try await Task.sleep(for: .milliseconds(350))
        result = try await snapshot(skipping: previous)
        if ContinuousClock.now >= deadline && result.loading {
          throw StorageError("Resy did not finish loading the next page. Please try again.")
        }
      } while result.loading
      if result.count == previous { break }
      guard result.count > previous else {
        throw StorageError("Resy’s reservation history changed. Please try again.")
      }
      bookings.append(contentsOf: result.bookings)
      progress(result.count, result.count - bookings.count)
    }
    return bookings
  }
}
