import Foundation

struct JournalGuideDetails: Sendable {
  var description = ""
  var currentListing: String?
  var facilities = ""
  var website = ""
  var guideURL = ""
  var price = ""
  var phone = ""
  var awards: [String] = []

  static func load(_ db: SQLiteConnection, id: String) throws -> Self {
    guard id.hasPrefix("michelin-"), let number = Int64(id.dropFirst(9)) else { return .init() }
    let key: [SQLValue] = [.integer(number)]
    guard
      let row = try db.rows(
        """
        SELECT r.description,r.facilities_and_services,r.website_url,r.url,r.phone_number,c.price,c.distinction,c.green_star,c.restaurant_id AS listed_id
        FROM catalog.restaurants r LEFT JOIN catalog.current_listings c ON c.restaurant_id=r.id WHERE r.id=?
        """, key
      ).first
    else { return .init() }
    var value = Self()
    value.description = row.string("description") ?? ""
    if value.description.isEmpty {
      value.description = try GuideDescriptions.text(for: number, db: db) ?? ""
    }
    value.facilities = row.string("facilities_and_services") ?? ""
    value.website = row.string("website_url") ?? ""
    value.guideURL = row.string("url") ?? ""
    value.phone = row.string("phone_number") ?? ""
    value.price = row.string("price") ?? ""
    if row.int("listed_id") != nil {
      let current = [
        row.string("distinction"), row.int("green_star") == 1 ? "Green Star" : nil,
        row.string("price"),
      ].compactMap { $0 }.filter { !$0.isEmpty }
      value.currentListing =
        current.isEmpty ? "Listed in the Michelin Guide" : current.joined(separator: " · ")
    }
    value.awards = try db.rows(
      "SELECT year,distinction,green_star FROM catalog.restaurant_awards WHERE restaurant_id=? ORDER BY year DESC",
      key
    ).map { row in
      let award = [row.string("distinction"), row.int("green_star") == 1 ? "Green Star" : nil]
        .compactMap { $0 }.joined(separator: ", ")
      return "\(row.int("year") ?? 0)   \(award)"
    }
    return value
  }
}
