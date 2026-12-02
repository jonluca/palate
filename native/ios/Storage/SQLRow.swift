import Foundation
import SQLite3

struct SQLRow: Sendable {
  struct Columns: Sendable {
    let sourceColumns: [Int32]
    let indices: [String: Int]

    init(_ statement: OpaquePointer) {
      let count = sqlite3_column_count(statement)
      var sourceColumns: [Int32] = []
      sourceColumns.reserveCapacity(Int(count))
      var indices = [String: Int](minimumCapacity: Int(count))
      for index in 0..<count {
        let name = String(cString: sqlite3_column_name(statement, index))
        if let slot = indices[name] {
          // Only the final column with this name is observable by callers.
          sourceColumns[slot] = index
        } else {
          indices[name] = sourceColumns.count
          sourceColumns.append(index)
        }
      }
      self.sourceColumns = sourceColumns
      self.indices = indices
    }
  }

  private let columns: Columns
  private let values: [SQLValue]

  init(_ statement: OpaquePointer, columns: Columns) {
    self.columns = columns
    values = columns.sourceColumns.map { index in
      switch sqlite3_column_type(statement, index) {
      case SQLITE_INTEGER: return .integer(sqlite3_column_int64(statement, index))
      case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, index))
      case SQLITE_TEXT:
        let bytes = sqlite3_column_bytes(statement, index)
        let buffer = UnsafeBufferPointer(
          start: sqlite3_column_text(statement, index), count: Int(bytes))
        return .text(String(decoding: buffer, as: UTF8.self))
      case SQLITE_BLOB:
        guard let data = sqlite3_column_blob(statement, index) else { return .blob(Data()) }
        return .blob(Data(bytes: data, count: Int(sqlite3_column_bytes(statement, index))))
      default: return .null
      }
    }
  }

  subscript(_ key: String) -> SQLValue {
    guard let index = columns.indices[key] else { return .null }
    return values[index]
  }

  func string(_ key: String) -> String? {
    switch self[key] {
    case .text(let value): value
    case .integer(let value): String(value)
    case .real(let value): String(value)
    default: nil
    }
  }

  func double(_ key: String) -> Double? {
    switch self[key] {
    case .real(let value): value
    case .integer(let value): Double(value)
    case .text(let value): Double(value)
    default: nil
    }
  }

  func int(_ key: String) -> Int? {
    switch self[key] {
    case .integer(let value): Int(exactly: value)
    case .real(let value): Int(exactly: value)
    case .text(let value): Int(value)
    default: nil
    }
  }
}
