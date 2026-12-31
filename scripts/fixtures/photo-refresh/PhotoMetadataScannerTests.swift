enum PhotoMetadataScannerTests {
  static func run(_ database: PalateDatabase) async throws {
    try await database.write { db in
      let ids = (0..<256).map { "asset-\($0)/L0/001" }
      let fresh = try PhotoLibraryReader.knownIdentifiers(ids, in: nil)
      let missing = try PhotoLibraryReader.knownIdentifiers(ids, in: db)
      precondition(fresh.isEmpty && missing.isEmpty)
      let saved = ids.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
      try db.execute(
        "INSERT INTO photos(id,uri,creationTime) SELECT value,'file',1 FROM json_each(?)", [.json(saved)])
      let mixed = try PhotoLibraryReader.knownIdentifiers(ids, in: db)
      let known = try PhotoLibraryReader.knownIdentifiers(saved, in: db)
      precondition(mixed == Set(saved) && known == mixed)
      try db.execute("DELETE FROM photos WHERE id IN (SELECT value FROM json_each(?))", [.json(saved)])
      let afterRemoval = try PhotoLibraryReader.knownIdentifiers(ids, in: db)
      precondition(afterRemoval.isEmpty)
    }
    print("Passed fresh, missing, mixed and fully known metadata pages")
  }
}
