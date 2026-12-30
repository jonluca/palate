package protocol OptionError: Error {
  static func missingValue(option: String) -> Self
  static func invalidInteger(option: String, value: String) -> Self
  static func unknownOption(_ option: String) -> Self
}
