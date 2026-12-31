import Foundation

/// A separate WAL reader keeps the name-only fallback off the journal actor.
actor ReservationGuideReader {
  private weak var owner: PalateDatabase?
  private var reader: SQLiteConnection?
  private var lastChange: Int?
  private var names: [Data: String] = [:]
  private var unique: [String: Int] = [:]

  func read<T: Sendable>(
    _ requested: Set<String>, from database: PalateDatabase, url: URL,
    finish: @Sendable (SQLiteConnection, [String: ProviderBooking.Match]) throws -> T
  ) throws -> T {
    try Task.checkCancellation()
    if owner !== database {
      reader = try SQLiteConnection(url: url, readOnly: true)
      owner = database
      lastChange = nil
    }
    guard let reader else { throw StorageError("Journal unavailable.") }
    return try reader.transaction(deferred: true) {
      // Read the guide and exclusions in the same snapshot, including after a guide swap.
      let change = try reader.first("PRAGMA main.data_version")?.int("data_version")
      if lastChange == nil || lastChange != change { try refresh(reader, change: change) }
      var matches: [String: ProviderBooking.Match] = [:]
      for key in requested {
        guard let id = unique[key], let row = try reader.first(
          "SELECT id,name,latitude,longitude,address,cuisine,award FROM michelin_restaurants WHERE rowid=?",
          [.integer(Int64(id))])
        else { continue }
        matches[key] = ReservationHistory.guideMatch(row)
      }
      try Task.checkCancellation()
      return try finish(reader, matches)
    }
  }

  private func refresh(_ reader: SQLiteConnection, change: Int?) throws {
    // Reuse only identical bytes. Legacy normalization distinguishes some Unicode equivalents.
    var keys: [Data: String] = [:]
    var ids: [String: Int] = [:]
    var ambiguous = Set<String>()
    try reader.forEach(
      """
      SELECT rowid,name FROM michelin_restaurants WHERE datasetVersion IN (
        (SELECT value FROM app_metadata WHERE key='michelin_dataset_version'),
        'historical-'||(SELECT value FROM app_metadata WHERE key='michelin_dataset_version'))
      """
    ) { row in
      try Task.checkCancellation()
      guard let id = row.int("rowid"), let name = row.string("name") else { return }
      let bytes = Data(name.utf8)
      guard let key = names[bytes] ?? ReservationHistory.placeKey(name) else { return }
      keys[bytes] = key
      if ids.updateValue(id, forKey: key) != nil { ambiguous.insert(key) }
    }
    for key in ambiguous { ids[key] = nil }
    names = keys
    unique = ids
    lastChange = change
  }
}
