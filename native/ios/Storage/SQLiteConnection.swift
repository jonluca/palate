import Foundation
import SQLite3

// Confine each connection and its prepared statements to one actor or synchronous operation.
final class SQLiteConnection {
  private let handle: OpaquePointer
  private final class Statement {
    let handle: OpaquePointer
    private var generation: Int32 = -1
    private var columns: SQLRow.Columns?

    init(_ handle: OpaquePointer) { self.handle = handle }

    // sqlite3_step may reprepare SELECT * against a new schema before its first row.
    func resultColumns() -> SQLRow.Columns {
      let current = sqlite3_stmt_status(handle, SQLITE_STMTSTATUS_REPREPARE, 0)
      if let columns, current == generation { return columns }
      let layout = SQLRow.Columns(handle)
      columns = layout
      generation = current
      return layout
    }

    deinit { sqlite3_finalize(handle) }
  }

  private var statements: [String: Statement] = [:]
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  init(url: URL, readOnly: Bool = false) throws {
    var connection: OpaquePointer?
    let flags =
      (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
      | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
    let result = sqlite3_open_v2(url.path, &connection, flags, nil)
    guard result == SQLITE_OK, let connection else {
      let message =
        connection.map { String(cString: sqlite3_errmsg($0)) }
        ?? "Cannot allocate SQLite connection."
      sqlite3_close(connection)
      throw StorageError(message)
    }
    handle = connection
    sqlite3_busy_timeout(handle, 5_000)
    try Self.registerDistance(on: handle)
    try Self.registerSearch(on: handle)
  }

  private static func registerSearch(on handle: OpaquePointer) throws {
    let code = sqlite3_create_function_v2(
      handle, "palate_contains_lowercase", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
      nil,
      { context, count, argv in
        guard count == 2, let argv, let text = sqlite3_value_text(argv[0]),
          let query = sqlite3_value_text(argv[1])
        else {
          sqlite3_result_int(context, 0)
          return
        }
        let haystack = String(
          decoding: UnsafeBufferPointer(start: text, count: Int(sqlite3_value_bytes(argv[0]))),
          as: UTF8.self)
        let needle = String(
          decoding: UnsafeBufferPointer(start: query, count: Int(sqlite3_value_bytes(argv[1]))),
          as: UTF8.self)
        sqlite3_result_int(
          context, needle.isEmpty || haystack.lowercased().contains(needle) ? 1 : 0)
      }, nil, nil, nil)
    guard code == SQLITE_OK else { throw StorageError(String(cString: sqlite3_errmsg(handle))) }
    let collation = sqlite3_create_collation_v2(
      handle, "palate_locale", SQLITE_UTF8, nil,
      { _, lhsSize, lhs, rhsSize, rhs in
        let left = String(
          decoding: UnsafeRawBufferPointer(start: lhs, count: Int(lhsSize)), as: UTF8.self)
        let right = String(
          decoding: UnsafeRawBufferPointer(start: rhs, count: Int(rhsSize)), as: UTF8.self)
        return Int32(left.localizedCompare(right).rawValue)
      }, nil)
    guard collation == SQLITE_OK else {
      throw StorageError(String(cString: sqlite3_errmsg(handle)))
    }
  }

  deinit {
    statements.removeAll()
    sqlite3_close_v2(handle)
  }

  private func failure() -> StorageError { StorageError(String(cString: sqlite3_errmsg(handle))) }

  func script(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
  }

  private func withStatement<T>(
    _ sql: String, _ args: [SQLValue], _ body: (Statement) throws -> T
  ) throws -> T {
    let preparedStatement: Statement
    if let cached = statements.removeValue(forKey: sql) {
      preparedStatement = cached
    } else {
      var prepared: OpaquePointer?
      guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
        throw failure()
      }
      preparedStatement = Statement(prepared)
    }
    let statement = preparedStatement.handle
    defer {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
      // Keep memory bounded even while viewport filters and search generate new SQL shapes.
      if statements.count >= 96, let victim = statements.keys.first {
        statements.removeValue(forKey: victim)
      }
      statements[sql] = preparedStatement
    }
    guard sqlite3_bind_parameter_count(statement) == args.count else {
      throw StorageError("Incorrect number of SQLite parameters.")
    }
    for (offset, value) in args.enumerated() {
      let index = Int32(offset + 1)
      let code: Int32
      switch value {
      case .null: code = sqlite3_bind_null(statement, index)
      case .integer(let number): code = sqlite3_bind_int64(statement, index, number)
      case .real(let number): code = sqlite3_bind_double(statement, index, number)
      case .text(let text):
        code = sqlite3_bind_text64(
          statement, index, text, UInt64(text.utf8.count), transient, UInt8(SQLITE_UTF8))
      case .blob(let data):
        code =
          data.isEmpty
          ? sqlite3_bind_zeroblob(statement, index, 0)
          : data.withUnsafeBytes {
            sqlite3_bind_blob64(statement, index, $0.baseAddress, UInt64($0.count), transient)
          }
      }
      guard code == SQLITE_OK else { throw failure() }
    }
    return try body(preparedStatement)
  }

  var filePath: String? { sqlite3_db_filename(handle, "main").map { String(cString: $0) } }
  var changes: Int { Int(sqlite3_changes(handle)) }

  func execute(_ sql: String, _ args: [SQLValue] = []) throws {
    try withStatement(sql, args) { prepared in
      let statement = prepared.handle
      var code = sqlite3_step(statement)
      while code == SQLITE_ROW { code = sqlite3_step(statement) }
      guard code == SQLITE_DONE else { throw failure() }
    }
  }

  func forEach(_ sql: String, _ args: [SQLValue] = [], _ body: (SQLRow) throws -> Void) throws {
    try withStatement(sql, args) { prepared in
      let statement = prepared.handle
      var code = sqlite3_step(statement)
      if code == SQLITE_ROW {
        let columns = prepared.resultColumns()
        repeat {
          try body(SQLRow(statement, columns: columns))
          code = sqlite3_step(statement)
        } while code == SQLITE_ROW
      }
      guard code == SQLITE_DONE else { throw failure() }
    }
  }

  func first(_ sql: String, _ args: [SQLValue] = []) throws -> SQLRow? {
    try first(sql, args) { SQLRow($0.handle, columns: $0.resultColumns()) }
  }

  func hasRow(_ sql: String, _ args: [SQLValue] = []) throws -> Bool {
    try first(sql, args) { _ in true } ?? false
  }

  private func first<T>(_ sql: String, _ args: [SQLValue], _ read: (Statement) -> T) throws -> T? {
    try withStatement(sql, args) { prepared in
      switch sqlite3_step(prepared.handle) {
      case SQLITE_ROW: return read(prepared)
      case SQLITE_DONE: return nil
      default: throw failure()
      }
    }
  }

  func rows(_ sql: String, _ args: [SQLValue] = []) throws -> [SQLRow] {
    try rows(sql, args, map: { $0 })
  }

  func rows<T>(_ sql: String, _ args: [SQLValue] = [], map: (SQLRow) throws -> T) throws -> [T] {
    var result: [T] = []
    try forEach(sql, args) { result.append(try map($0)) }
    return result
  }

  func transaction<T>(deferred: Bool = false, _ operation: () throws -> T) throws -> T {
    try execute(deferred ? "BEGIN DEFERRED" : "BEGIN IMMEDIATE")
    do {
      let result = try operation()
      try execute("COMMIT")
      return result
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }
}
