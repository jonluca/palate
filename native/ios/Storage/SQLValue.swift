import Foundation

enum SQLValue: Sendable, Equatable {
  case integer(Int64)
  case real(Double)
  case text(String)
  case blob(Data)
  case null

  static func json(_ value: some Encodable) throws -> Self {
    .text(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
  }
}
