import Foundation
import SQLite3

package struct PhotoAssetDatabaseIndex: Equatable, Sendable {
  private typealias IndexError = PhotoAssetDatabaseIndexError
  let metricsByIdentifier: [String: PhotoAssetScanStoredMetrics]

  init(databasePath: String, identifiers: [String]? = nil) throws {
    if identifiers?.isEmpty == true {
      metricsByIdentifier = [:]
      return
    }

    try Self.validatePath(databasePath)
    do {
      metricsByIdentifier = try Self.load(databasePath, identifiers)
    } catch let error as IndexError {
      // Apple SQLite can't open a checkpointed WAL backup read-only without its
      // sidecars. Never bypass a live WAL or tell SQLite a live file is immutable.
      guard case .schemaReadFailed(SQLITE_CANTOPEN, _) = error else { throw error }
      let file = URL(fileURLWithPath: databasePath).resolvingSymlinksInPath()
      let manager = FileManager.default
      func standaloneDate() throws -> Date? {
        for suffix in ["-wal", "-shm", "-journal"] where manager.fileExists(atPath: file.path + suffix) {
          return nil
        }
        return try manager.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
      }
      guard let modified = try standaloneDate() else { throw error }
      let copy = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try manager.copyItem(at: file, to: copy)
      defer { try? manager.removeItem(at: copy) }
      guard try standaloneDate() == modified else { throw error }
      metricsByIdentifier = try Self.load(copy.absoluteString + "?immutable=1", identifiers, uri: true)
    }
  }

  private static func load(_ path: String, _ identifiers: [String]?, uri: Bool = false) throws
    -> [String: PhotoAssetScanStoredMetrics]
  {
    try Task.checkCancellation()
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | (uri ? SQLITE_OPEN_URI : 0)
    let code = sqlite3_open_v2(path, &handle, flags, nil)
    defer { sqlite3_close_v2(handle) }
    guard code == SQLITE_OK, let db = handle else {
      throw IndexError.openFailed(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }
    guard sqlite3_db_readonly(db, "main") == 1 else {
      throw IndexError.openFailed(code: SQLITE_READONLY, message: "Expected a read-only photo database")
    }
    sqlite3_extended_result_codes(db, 1)
    sqlite3_busy_timeout(db, 1_000)

    // Keep schema validation and all lookup batches on the same committed WAL snapshot.
    let begin = sqlite3_exec(db, "BEGIN", nil, nil, nil)
    guard begin == SQLITE_OK else {
      throw IndexError.schemaReadFailed(code: begin, message: String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
    try Self.validateSchema(db)

    var metrics: [String: PhotoAssetScanStoredMetrics] = [:]
    if let identifiers {
      let ids = Array(Set(identifiers))
      metrics.reserveCapacity(ids.count)
      for start in stride(from: 0, to: ids.count, by: 500) {
        try Self.read(db, identifiers: ids[start..<min(start + 500, ids.count)], into: &metrics)
      }
    } else {
      try Self.read(db, identifiers: nil, into: &metrics)
    }
    return metrics
  }

  package static func validatePath(_ databasePath: String) throws {
    var directory: ObjCBool = false
    guard !databasePath.utf8.contains(0),
      FileManager.default.fileExists(atPath: databasePath, isDirectory: &directory), !directory.boolValue
    else { throw IndexError.invalidPath(databasePath) }
  }

  private static func prepare(_ sql: String, in db: OpaquePointer) throws -> OpaquePointer {
    var statement: OpaquePointer?
    let code = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
    guard code == SQLITE_OK, let statement else {
      throw IndexError.schemaReadFailed(code: code, message: String(cString: sqlite3_errmsg(db)))
    }
    return statement
  }

  private static func validateSchema(_ db: OpaquePointer) throws {
    let statement = try prepare(
      """
      SELECT count(*) FROM pragma_table_info('photos')
      WHERE EXISTS(SELECT 1 FROM sqlite_schema WHERE name='photos' AND type='table')
        AND ((name='id' AND upper(type)='TEXT' AND pk>0)
          OR (name='creationTime' AND upper(type)='INTEGER' AND "notnull"=1)
          OR (name IN ('latitude','longitude') AND upper(type)='REAL' AND "notnull"=0))
      """, in: db)
    defer { sqlite3_finalize(statement) }
    let code = sqlite3_step(statement)
    guard code == SQLITE_ROW else {
      throw IndexError.schemaReadFailed(code: code, message: String(cString: sqlite3_errmsg(db)))
    }
    guard sqlite3_column_int(statement, 0) == 4 else { throw IndexError.incompatibleSchema }
  }

  private static func read(
    _ db: OpaquePointer, identifiers: ArraySlice<String>?,
    into metrics: inout [String: PhotoAssetScanStoredMetrics]
  ) throws {
    var sql = "SELECT id,creationTime,latitude,longitude FROM photos"
    if let identifiers {
      sql += " WHERE id IN (" + Array(repeating: "?", count: identifiers.count).joined(separator: ",") + ")"
    }
    let statement = try prepare(sql, in: db)
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, id) in (identifiers ?? []).enumerated() {
      let code = sqlite3_bind_text64(statement, Int32(index + 1), id, UInt64(id.utf8.count), transient, UInt8(SQLITE_UTF8))
      guard code == SQLITE_OK else {
        throw IndexError.rowReadFailed(code: code, message: String(cString: sqlite3_errmsg(db)))
      }
    }

    var row = 0
    var code = sqlite3_step(statement)
    while code == SQLITE_ROW {
      if row.isMultiple(of: 256) { try Task.checkCancellation() }
      row += 1
      guard sqlite3_column_type(statement, 0) == SQLITE_TEXT,
        let bytes = sqlite3_column_text(statement, 0),
        let id = String(bytes: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, 0))),
          encoding: .utf8), !id.isEmpty
      else { throw IndexError.invalidIdentifier(row: row) }

      func number(_ index: Int32, _ name: String) throws -> Double? {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_NULL: nil
        case SQLITE_INTEGER, SQLITE_FLOAT: sqlite3_column_double(statement, index)
        default: throw IndexError.invalidColumnType(column: name, row: row)
        }
      }
      let time = try number(1, "creationTime")
      let latitude = try number(2, "latitude")
      let longitude = try number(3, "longitude")
      let located: Bool
      if let latitude, let longitude {
        located = PhotoAssetLocation(latitude: latitude, longitude: longitude) != nil
      } else {
        located = false
      }
      let value = PhotoAssetScanStoredMetrics(
        hasUsableCreationTime: time?.isFinite == true, hasValidLocation: located)
      guard metrics.updateValue(value, forKey: id) == nil else {
        throw IndexError.duplicateIdentifier(row: row)
      }
      code = sqlite3_step(statement)
    }
    guard code == SQLITE_DONE else {
      throw IndexError.rowReadFailed(code: code, message: String(cString: sqlite3_errmsg(db)))
    }
  }
}
