import Foundation
import SQLite3

struct SQLRow: Sendable {
  private let values: [String: SQLValue]

  init(_ statement: OpaquePointer, names: [String]) {
    var columns = [String: SQLValue](minimumCapacity: names.count)
    for (index, name) in names.enumerated() {
      let column = Int32(index)
      switch sqlite3_column_type(statement, column) {
      case SQLITE_INTEGER: columns[name] = .integer(sqlite3_column_int64(statement, column))
      case SQLITE_FLOAT: columns[name] = .real(sqlite3_column_double(statement, column))
      case SQLITE_TEXT:
        let bytes = sqlite3_column_bytes(statement, column)
        let buffer = UnsafeBufferPointer(
          start: sqlite3_column_text(statement, column), count: Int(bytes))
        columns[name] = .text(String(decoding: buffer, as: UTF8.self))
      case SQLITE_BLOB:
        if let data = sqlite3_column_blob(statement, column) {
          columns[name] = .blob(
            Data(bytes: data, count: Int(sqlite3_column_bytes(statement, column))))
        } else {
          columns[name] = .blob(Data())
        }
      default: columns[name] = .null
      }
    }
    values = columns
  }

  subscript(_ key: String) -> SQLValue { values[key] ?? .null }

  func string(_ key: String) -> String? {
    switch values[key] {
    case .text(let value): value
    case .integer(let value): String(value)
    case .real(let value): String(value)
    default: nil
    }
  }

  func double(_ key: String) -> Double? {
    switch values[key] {
    case .real(let value): value
    case .integer(let value): Double(value)
    case .text(let value): Double(value)
    default: nil
    }
  }

  func int(_ key: String) -> Int? {
    switch values[key] {
    case .integer(let value): Int(exactly: value)
    case .real(let value): Int(exactly: value)
    case .text(let value): Int(value)
    default: nil
    }
  }
}
