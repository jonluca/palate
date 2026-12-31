import Foundation

enum OpenTableReservations {
  private struct Card: Sendable {
    let detail: URL
    let sourceID: String
    let restaurantID, name, dateText: String?
    let canceled: Bool
    let seats: Int?
  }
  private struct Page {
    let cards: [Card]
    let hasNext: Bool
  }
  private static let provider = ReservationProvider.openTable

  private static func dashboard(_ data: Data, firstPage: Bool) throws -> Page {
    let doc = try ReservationHTML(data)
    var result: [Card] = []
    var recognized = false
    for heading in doc.nodes("//h2") {
      let title = doc.text(heading)?.lowercased()
      guard title == "past reservations" || title == "past invites" else { continue }
      recognized = true
      let invite = title == "past invites"
      if invite && !firstPage { continue }
      for link in doc.nodes("../descendant::a[@href]", at: heading) {
        guard let href = doc.attribute("href", on: link),
          let url = URL(string: href, relativeTo: provider.account)?.absoluteURL,
          provider.accepts(url), url.path == "/booking/view"
        else { continue }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
        func item(_ name: String) -> String? { query.first(where: { $0.name == name })?.value }
        let id = [
          invite ? "invite" : "reservation", item("rid"), item("confnumber"), item("invitationId"),
        ].compactMap { $0 }.joined(separator: "-")
        let spans = doc.nodes(".//span", at: link).compactMap(doc.text)
        let name =
          doc.attribute("alt", on: doc.nodes(".//img[@alt]", at: link).first) ?? spans.first
        let date = spans.lazy.compactMap {
          $0.wholeMatch(of: /(?i)(?<seats>\d+)\s*(?<date>(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec).+)/)
        }.first
        result.append(
          .init(
            detail: url, sourceID: id, restaurantID: item("rid"), name: name, dateText: date.map { String($0.date) },
            canceled: spans.contains(where: canceled),
            seats: date.flatMap { Int($0.seats) }))
      }
    }
    guard recognized else { throw ReservationHTTP.signIn(.openTable) }
    let hasNext = doc.nodes("//button|//a").contains {
      let label = doc.attribute("aria-label", on: $0) ?? doc.text($0) ?? ""
      return label.localizedCaseInsensitiveContains("next page")
        && doc.attribute("disabled", on: $0) == nil
        && doc.attribute("aria-disabled", on: $0) != "true"
    }
    return Page(cards: result, hasNext: hasNext)
  }

  private static func canceled(_ value: String) -> Bool {
    value.range(of: #"\bcancell?ed\b"#, options: [.regularExpression, .caseInsensitive]) != nil
      || value.lowercased() == "cancel"
  }

  private static func parse(_ card: Card, _ data: Data?) throws -> ProviderBooking? {
    let doc = try data.map(ReservationHTML.init)
    func field(_ key: String) -> String? {
      guard let doc else { return nil }
      return doc.text(doc.nodes("//*[@data-test='\(key)' or @data-testid='\(key)']").first)
    }
    if let doc, field("restaurant-name") == nil, field("reservation-state") == nil,
      !doc.nodes(
        "//input[@type='password']|//iframe[contains(@src,'captcha')]|//*[@id='px-captcha']"
      ).isEmpty
    {
      throw ReservationHTTP.signIn(.openTable)
    }
    let detail = field("reservation-date-time")
    guard !card.canceled, field("reservation-state").map(canceled) != true,
      let name = field("restaurant-name") ?? card.name,
      !name.isEmpty
    else { return nil }
    let dateText = card.dateText ?? detail ?? ""
    let dayPattern = /(?i)\b(?<month>Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\.?\s+(?<day>\d{1,2})(?:,?\s+(?<year>\d{4}))?\b/
    guard let day = dateText.firstMatch(of: dayPattern) else { return nil }
    let year = day.year.map(String.init) ?? String(Calendar(identifier: .gregorian).component(.year, from: .now))
    let time = (detail ?? dateText).firstMatch(of: /(?i)\b(?<hour>\d{1,2})(?::(?<minute>\d{2}))?\s*(?<period>[AP])\.?M\.?/)
    let clock = time.map { "\($0.hour):\($0.minute ?? "00") \($0.period.uppercased())M" } ?? "12:00 AM"
    let text = "\(day.month.prefix(3)) \(day.day) \(year) \(clock)"
    guard let (date, local) = ReservationFields.wallDate(text, from: .openTable),
          date <= .now.addingTimeInterval(86400) else { return nil }
    let seats = field("reservation-party-size").flatMap { Int($0.prefix(while: \.isNumber)) } ?? card.seats
    let restaurant = card.restaurantID ?? ReservationFields.hash(name + ":null:null")
    let profile = doc.flatMap { doc in
      doc.nodes("//a[@href]").lazy.compactMap { doc.attribute("href", on: $0) }
        .compactMap { URL(string: $0, relativeTo: provider.account)?.absoluteURL }
        .first { provider.accepts($0) && $0.path.hasPrefix("/r/") }
    }
    return ReservationFields.booking(
      provider: .openTable, name: name, sourceID: card.sourceID, venueID: restaurant,
      date: date, seats: seats, website: profile?.absoluteString, localStart: local)
  }

  static func read(with http: ReservationHTTP) async throws -> [ProviderBooking] {
    var count = 1
    var cards: [Card] = []
    var seen = Set<String>()
    while true {
      let url = provider.account.appending(queryItems: [
        .init(name: "page", value: String(count)), .init(name: "pageSize", value: "200"),
      ])
      try Task.checkCancellation()
      let (data, status) = try await http.data(URLRequest(url: url))
      guard (200..<300).contains(status) else {
        throw StorageError("OpenTable could not load the dining dashboard.")
      }
      let page = try dashboard(data, firstPage: count == 1)
      let before = cards.count
      for card in page.cards where seen.insert(card.sourceID).inserted { cards.append(card) }
      if !page.hasNext { break }
      guard before != cards.count else {
        throw StorageError("OpenTable repeated a page of past reservations. Please try again.")
      }
      count += 1
    }
    return try await ReservationHistory.lookUp(cards) { card in
      let (data, status) = try await http.data(URLRequest(url: card.detail))
      // An expired detail link can still be imported using its dashboard card.
      return try parse(card, (200..<300).contains(status) ? data : nil)
    }
  }
}
