import Foundation

enum SQLValue: Sendable, Equatable {
  case integer(Int64)
  case real(Double)
  case text(String)
  case blob(Data)
  case null
}
