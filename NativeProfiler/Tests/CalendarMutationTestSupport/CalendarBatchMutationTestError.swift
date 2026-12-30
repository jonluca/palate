import CalendarBatchMutationCore
import Foundation

package enum CalendarBatchMutationTestError: String, CalendarMutationCodedError, LocalizedError {
  case commitFailed = "TEST_COMMIT_FAILED"
  case denied = "TEST_ACCESS_DENIED"
  case invalidTimeZone = "TEST_INVALID_TIME_ZONE"
  case operationFailed = "TEST_OPERATION_FAILED"

  package var calendarMutationCode: String { rawValue }

  package var errorDescription: String? {
    switch self {
    case .commitFailed:
      return "The test batch commit failed."
    case .denied:
      return "Calendar access is denied."
    case .invalidTimeZone:
      return "The test time zone is invalid."
    case .operationFailed:
      return "The requested test operation failed."
    }
  }
}
