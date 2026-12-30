import Foundation

struct JournalGuideDetails: Sendable {
  var description = ""
  var currentListing: String?
  var facilities: [String] = []
  var guideURL: URL?
  struct Award: Identifiable, Sendable {
    var id: Int { year }
    let year: Int, distinction: String, green: Bool, price: String
  }
  var awards: [Award] = []

  static func load(_ db: SQLiteConnection, id: String) throws -> Self {
    guard id.hasPrefix("michelin-"), let number = Int64(id.dropFirst(9)) else { return .init() }
    let key: [SQLValue] = [.integer(number)]
    guard
      let row = try db.first(
        """
        SELECT r.description,r.facilities_and_services,r.url,c.price,c.distinction,c.green_star,c.restaurant_id AS listed_id
        FROM catalog.restaurants r LEFT JOIN catalog.current_listings c ON c.restaurant_id=r.id WHERE r.id=?
        """, key
      )
    else { return .init() }
    var value = Self()
    value.description = row.string("description") ?? ""
    if value.description.isEmpty {
      value.description = try GuideDescriptions.text(for: number, db: db) ?? ""
    }
    value.facilities = (row.string("facilities_and_services") ?? "").split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    if let raw = row.string("url"), let url = URL(string: raw), url.scheme == "https", url.host != nil {
      value.guideURL = url
    }
    if row.int("listed_id") != nil {
      let current = [
        row.string("distinction"), row.int("green_star") == 1 ? "Green Star" : nil,
        row.string("price"),
      ].compactMap { $0 }.filter { !$0.isEmpty }
      value.currentListing =
        current.isEmpty ? "Listed in the Michelin Guide" : current.joined(separator: " · ")
    }
    value.awards = try db.rows(
      "SELECT year,distinction,green_star,price FROM catalog.restaurant_awards WHERE restaurant_id=? ORDER BY year DESC",
      key
    ) { row in
      Award(
        year: row.int("year") ?? 0, distinction: row.string("distinction") ?? "",
        green: row.int("green_star") == 1, price: row.string("price") ?? "")
    }
    return value
  }
}
