import Foundation

enum CalendarProfilerError: Error, LocalizedError {
  case parityMismatch(strategy: String, index: Int, expected: String, actual: String)

  var errorDescription: String? {
    switch self {
    case .parityMismatch(let strategy, let index, let expected, let actual):
      return "The \(strategy) results first differed from the reference at index \(index). "
        + "Expected checksum \(expected) and received \(actual)."
    }
  }
}
