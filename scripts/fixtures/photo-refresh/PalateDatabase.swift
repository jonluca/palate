import Foundation

/// Exercise the actual scanner transactions without booting the UI or opening a real journal.
actor PalateDatabase {
  private let db: SQLiteConnection

  init(url: URL) throws {
    db = try SQLiteConnection(url: url)
    try db.script(PalateSchema.tables)
    try db.execute(PalateSchema.photoExclusions)
    try db.execute("INSERT INTO app_metadata VALUES('photo_library_change_checkpoint','broken')")
  }

  func read<T: Sendable>(_ body: @Sendable (SQLiteConnection) throws -> T) throws -> T {
    try body(db)
  }

  func write<T: Sendable>(_ body: @Sendable (SQLiteConnection) throws -> T) throws -> T {
    try db.transaction { try body(db) }
  }

  func checkpoint() throws -> String {
    try db.rows("SELECT value FROM app_metadata WHERE key='photo_library_change_checkpoint'")[0]
      .string("value")!
  }
}
