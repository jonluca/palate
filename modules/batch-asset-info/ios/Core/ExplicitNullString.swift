/// Validation JSON distinguishes an unset environment value (null) from a missing field.
@propertyWrapper
struct ExplicitNullString: Codable, Equatable, Sendable {
  let wrappedValue: String?

  init(wrappedValue: String?) {
    self.wrappedValue = wrappedValue
  }

  init(from decoder: Decoder) throws {
    wrappedValue = try String?(from: decoder)
  }

  func encode(to encoder: Encoder) throws {
    try wrappedValue.encode(to: encoder)
  }
}
