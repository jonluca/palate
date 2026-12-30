import Foundation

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
        doc.text(node)?.firstMatch(of: /(?i)\b(\d+)\s+(?:guests?\b|people\b|x\s)/)
          .flatMap { Int($0.1) }
      }.first
      let source = ReservationFields.hash(name + ":" + local + ":" + (seats.map(String.init) ?? ""))
      return ReservationFields.booking(
        provider: .resy, name: name, sourceID: source,
        venueID: ReservationFields.hash(name), date: date, seats: seats, localStart: local)
    }
    return Page(bookings: rows, count: cards.count, loading: loading)
  }
}
