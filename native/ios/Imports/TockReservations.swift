import Foundation

enum TockReservations {
  private struct ID: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
      let c = try decoder.singleValueContainer()
      if let text = try? c.decode(String.self) {
        value = text
      } else {
        value = String(try c.decode(Int64.self))
      }
    }
  }
  private struct Envelope<T: Decodable>: Decodable {
    let data: T?
    let errors: [Failure]?
    struct Failure: Decodable {}
  }
  private struct Count: Decodable {
    let reservationHistoryCount: HistoryCount?
    struct HistoryCount: Decodable { let pastBookingsCount: Int }
  }
  private struct Page: Decodable { let purchases: [Purchase] }
  private struct Purchase: Decodable {
    let id: ID?
    let business: Business?
    let cancelledOrRefunded: Bool?
    let ticketDateTime, city, country: String?
    let ticketCount: Int?
    struct Business: Decodable {
      let id: ID?
      let name, domainName: String?
    }
  }

  private static func request<T: Decodable>(
    _ operation: String, _ query: String, variables: [String: Any],
    with http: ReservationHTTP, as: T.Type
  ) async throws -> T {
    let endpoint = ReservationProvider.tock.account.deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "api/graphql/" + operation)
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "operationName": operation, "query": query, "variables": variables,
    ])
    let (data, status) = try await http.data(request)
    guard (200..<300).contains(status),
      let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data),
      envelope.errors?.isEmpty != false, let value = envelope.data
    else { throw ReservationHTTP.signIn(.tock) }
    return value
  }

  static func read(with http: ReservationHTTP) async throws -> [ProviderBooking] {
    let count = try await request(
      "ReservationHistoryCount",
      "query ReservationHistoryCount { reservationHistoryCount { pastBookingsCount } }",
      variables: [:], with: http, as: Count.self)
    guard let total = count.reservationHistoryCount?.pastBookingsCount, total >= 0 else {
      throw ReservationHTTP.signIn(.tock)
    }
    let query = """
      query PatronReservationHistory($offset: Int!, $limit: Int!, $selection: String!) {
        purchases(offset: $offset, limit: $limit, selection: $selection) {
          id business { id domainName name } cancelledOrRefunded city country ticketCount ticketDateTime
        }
      }
      """
    var offset = 0
    var bookings: [ProviderBooking] = []
    var seen = Set<String>()
    let iso = ISO8601DateFormatter()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions.insert(.withFractionalSeconds)
    while offset < total {
      let page = try await request(
        "PatronReservationHistory", query,
        variables: ["offset": offset, "limit": min(1000, total - offset), "selection": "PAST"],
        with: http, as: Page.self)
      guard !page.purchases.isEmpty else {
        throw StorageError("Tock returned an incomplete reservation history. Please try again.")
      }
      let ids = page.purchases.compactMap { $0.id?.value }
      if !ids.isEmpty && ids.allSatisfy(seen.contains) {
        throw StorageError("Tock repeated a page of reservations. Please try again.")
      }
      seen.formUnion(ids)
      offset += page.purchases.count
      for purchase in page.purchases {
        guard purchase.cancelledOrRefunded != true, let name = purchase.business?.name,
          !name.isEmpty,
          let time = purchase.ticketDateTime
        else { continue }
        let absolute = fractional.date(from: time) ?? iso.date(from: time)
        let local =
          absolute == nil
          ? ReservationFields.wallDate(
            time, patterns: ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"]) : nil
        guard let date = absolute ?? local?.0, absolute == nil || date <= .now else { continue }
        let fallback = ReservationFields.hash(
          name + ":" + String(Int64((date.timeIntervalSince1970 * 1000).rounded())))
        let venue =
          purchase.business?.id?.value ?? purchase.business?.domainName
          ?? ReservationFields.hash(name + ":null:null")
        let address = [purchase.city, purchase.country].compactMap { $0 }.filter { !$0.isEmpty }
          .joined(separator: ", ")
        bookings.append(
          ReservationFields.booking(
            provider: .tock, name: name,
            sourceID: purchase.id?.value ?? fallback, venueID: venue, date: date,
            address: address.isEmpty ? nil : address,
            seats: purchase.ticketCount,
            website: purchase.business?.domainName.map { "https://www.exploretock.com/" + $0 },
            localStart: local?.1))
      }
    }
    return bookings
  }
}
