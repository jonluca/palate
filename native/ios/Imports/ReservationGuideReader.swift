import Foundation

/// A name-only fallback is needed when neither the provider, journal nor MapKit can locate a
/// booking. A separate WAL reader keeps this occasional whole-guide pass off the journal actor.
actor ReservationGuideReader {
  private struct Name {
    let raw: String
    let key: String?
  }

  private weak var owner: PalateDatabase?
  private var reader: SQLiteConnection?
  private var lastChange: Int?
  private var names: [Name] = []
  private var unique: [String: Int] = [:]

  func read<T: Sendable>(
    _ requested: Set<String>, from database: PalateDatabase, url: URL,
    finish: @Sendable (SQLiteConnection, [String: ProviderBooking.Match]) throws -> T
  ) throws -> T {
    try Task.checkCancellation()
    if owner !== database || reader == nil {
      reader = try SQLiteConnection(url: url, readOnly: true)
      owner = database
      lastChange = nil
      names = []
    }
    guard let reader else { throw StorageError("Journal unavailable.") }
    return try reader.transaction(deferred: true) {
      // All writes, including guide replacements and review exclusions, come from other
      // connections. data_version and the final exclusion checks share this read snapshot.
      let change = try reader.first("PRAGMA main.data_version")?.int("data_version")
      if lastChange == nil || lastChange != change {
        // Keep the prior allocation across unrelated journal saves. If interrupted, the
        // next read rescans every row before it uses this partially refreshed buffer.
        lastChange = nil
        var offset = 0
        unique.removeAll(keepingCapacity: true)
        var ambiguous = Set<String>()
        try reader.forEach(
          """
          SELECT rowid,name FROM michelin_restaurants WHERE datasetVersion IN (
            (SELECT value FROM app_metadata WHERE key='michelin_dataset_version'),
            'historical-'||(SELECT value FROM app_metadata WHERE key='michelin_dataset_version'))
          """
        ) { row in
          if offset.isMultiple(of: 256) { try Task.checkCancellation() }
          guard let rowID = row.int("rowid"), let name = row.string("name") else { return }
          // Reuse only identical input bytes. Some canonically equivalent Unicode names
          // have different keys under the journal's legacy normalization rules.
          if offset == names.count {
            names.append(Name(raw: name, key: ReservationHistory.placeKey(name)))
          } else if !names[offset].raw.utf8.elementsEqual(name.utf8) {
            names[offset] = Name(raw: name, key: ReservationHistory.placeKey(name))
          }
          if let key = names[offset].key, unique.updateValue(rowID, forKey: key) != nil {
            ambiguous.insert(key)
          }
          offset += 1
        }
        for key in ambiguous { unique[key] = nil }
        names.removeLast(names.count - offset)
        lastChange = change
      }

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
}
