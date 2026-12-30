import Foundation

enum OpenTableReservations {
  private struct Card: Sendable {
    let detail: URL
    let sourceID: String
    let restaurantID, name, dateText, status: String?
    let seats: Int?
  }
  private struct Page {
    let cards: [Card]
    let hasNext: Bool
  }
  private static let month =
    #"(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"#

  private static let dateSpan = try? NSRegularExpression(
    pattern: #"^(\d+)\s*("# + month + #".+)$"#, options: .caseInsensitive)
  private static let dayPattern = try? NSRegularExpression(
    pattern: #"\b"# + month + #"\.?\s+(\d{1,2})(?:,?\s+(\d{4}))?\b"#, options: .caseInsensitive)
  private static let timePattern = try? NSRegularExpression(
    pattern: #"\b(\d{1,2})(?::(\d{2}))?\s*([AP])\.?M\.?"#, options: .caseInsensitive)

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
          let url = URL(string: href, relativeTo: ReservationProvider.openTable.account)?
            .absoluteURL,
          ReservationProvider.openTable.accepts(url), url.path == "/booking/view"
        else { continue }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
        func item(_ name: String) -> String? { query.first(where: { $0.name == name })?.value }
        let id = [
          invite ? "invite" : "reservation", item("rid"), item("confnumber"), item("invitationId"),
        ].compactMap { $0 }.joined(separator: "-")
        let spans = doc.nodes(".//span", at: link).compactMap(doc.text)
        let name =
          doc.attribute("alt", on: doc.nodes(".//img[@alt]", at: link).first) ?? spans.first
        let date = spans.lazy.compactMap { ReservationFields.captures(dateSpan, $0) }.first
        result.append(
          .init(
            detail: url, sourceID: id, restaurantID: item("rid"), name: name, dateText: date?[2],
            status: spans.first(where: canceled)
              ?? spans.first { $0.localizedCaseInsensitiveContains("reservation") },
            seats: date.flatMap { Int($0[1]) }))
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
    let states = [field("reservation-state"), card.status].compactMap { $0 }
    guard !states.contains(where: canceled), let name = field("restaurant-name") ?? card.name,
      !name.isEmpty
    else { return nil }
    let dateText = card.dateText ?? detail ?? ""
    guard let day = ReservationFields.captures(dayPattern, dateText) else { return nil }
    let year = day[3].isEmpty ? String(Calendar(identifier: .gregorian).component(.year, from: .now)) : day[3]
    let time = ReservationFields.captures(timePattern, detail ?? dateText)
    let clock =
      time.map { $0[1] + ":" + ($0[2].isEmpty ? "00" : $0[2]) + " " + $0[3].uppercased() + "M" }
      ?? "12:00 AM"
    let dayText = day[1].prefix(3) + " " + day[2] + " " + year + " " + clock
    guard let (date, local) = ReservationFields.wallDate(dayText, patterns: ["MMM d yyyy h:mm a"]),
      date <= .now.addingTimeInterval(86400)
    else { return nil }
    let seats = field("reservation-party-size").flatMap { Int($0.prefix(while: \.isNumber)) } ?? card.seats
    let restaurant = card.restaurantID ?? ReservationFields.hash(name + ":null:null")
    let profile = doc.flatMap { doc in
      doc.nodes("//a[@href]").lazy.compactMap { doc.attribute("href", on: $0) }
        .compactMap {
          URL(string: $0, relativeTo: ReservationProvider.openTable.account)?.absoluteURL
        }
        .first { ReservationProvider.openTable.accepts($0) && $0.path.hasPrefix("/r/") }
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
      let url = ReservationProvider.openTable.account.appending(queryItems: [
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
    return try await withThrowingTaskGroup(of: ProviderBooking?.self) { group in
      var remaining = cards.makeIterator()
      func enqueue(_ card: Card) {
        group.addTask {
          let (data, status) = try await http.data(URLRequest(url: card.detail))
          // An expired detail link can still be imported using its dashboard card.
          let detail = (200..<300).contains(status) ? data : nil
          return try parse(card, detail)
        }
      }
      for _ in 0..<4 { if let item = remaining.next() { enqueue(item) } }
      var bookings: [ProviderBooking] = []
      while let result = try await group.next() {
        if let result { bookings.append(result) }
        if let item = remaining.next() { enqueue(item) }
      }
      return bookings
    }
  }
}
