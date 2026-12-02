import Foundation

enum GuideDescriptions {
  static func text(for restaurant: Int64, db: SQLiteConnection) throws -> String? {
    let row = try db.rows(
      "SELECT payload FROM descriptions.description_blocks WHERE block=?",
      [.integer(restaurant / 32)]
    ).first
    guard let row, case .blob(let bytes) = row["payload"] else { return nil }
    let decoded = try (bytes as NSData).decompressed(using: .zlib) as Data
    return try JSONDecoder().decode([String: String].self, from: decoded)[String(restaurant)]
  }
}
