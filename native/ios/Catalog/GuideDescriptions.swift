import Foundation

enum GuideDescriptions {
  static func text(for restaurant: Int64, db: SQLiteConnection) throws -> String? {
    let row = try db.first(
      "SELECT payload FROM descriptions.description_blocks WHERE block=?",
      [.integer(restaurant / 512)]
    )
    guard let row, case .blob(let bytes) = row["payload"] else { return nil }
    let decoded = try (bytes as NSData).decompressed(using: .lzma) as Data
    return try JSONDecoder().decode([String: String].self, from: decoded)[String(restaurant)]
  }
}
