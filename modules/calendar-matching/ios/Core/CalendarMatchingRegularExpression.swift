import Foundation

internal struct CalendarMatchingRegularExpression: @unchecked Sendable {
  private let expression: NSRegularExpression

  internal init(
    _ pattern: String,
    options: NSRegularExpression.Options = []
  ) {
    do {
      let compatiblePattern = pattern.replacingOccurrences(
        of: #"\s"#,
        with: CalendarJavaScriptWhitespace.regularExpressionCharacterClass
      )
      expression = try NSRegularExpression(pattern: compatiblePattern, options: options)
    } catch {
      preconditionFailure("Invalid calendar matching regular expression: \(pattern)")
    }
  }

  internal func replacingMatches(in value: String, with replacement: String = "") -> String {
    let range = NSRange(location: 0, length: value.utf16.count)
    // Foundation builds a replacement string even when none of the text matched.
    guard expression.rangeOfFirstMatch(in: value, range: range).location != NSNotFound else {
      return value
    }
    return expression.stringByReplacingMatches(in: value, range: range, withTemplate: replacement)
  }

  internal func matches(_ value: String) -> Bool {
    let range = NSRange(location: 0, length: value.utf16.count)
    return expression.rangeOfFirstMatch(in: value, range: range).location != NSNotFound
  }
}
