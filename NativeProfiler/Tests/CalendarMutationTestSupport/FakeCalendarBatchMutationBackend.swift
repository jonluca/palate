import CalendarBatchMutationCore

package final class FakeCalendarBatchMutationBackend: CalendarBatchMutationBackend {
  package var prepareCreateError: (any Error)?
  package var prepareDeleteError: (any Error)?
  package var commitError: (any Error)?
  package var createHandler: (CalendarExportMutation) throws -> String = {
    "event-\($0.requestID)"
  }
  package var deleteHandler: (CalendarDeleteMutation) throws -> CalendarDeleteMutationOutcome = { _ in
    .deleted
  }

  package private(set) var prepareCreateCallCount = 0
  package private(set) var prepareDeleteCallCount = 0
  package private(set) var factoryCallCount = 0
  package private(set) var commitCallCount = 0
  package private(set) var discardCallCount = 0
  package private(set) var preparedCalendarID: String?
  package private(set) var preparedTimeZoneID: String?
  package private(set) var createdRequests: [CalendarExportMutation] = []
  package private(set) var deletedRequests: [CalendarDeleteMutation] = []

  package init() {}

  package func executor() -> CalendarBatchMutationExecutor<FakeCalendarBatchMutationBackend> {
    CalendarBatchMutationExecutor {
      self.factoryCallCount += 1
      return self
    }
  }

  package func prepareCreateBatch(calendarID: String, timeZoneID: String) throws {
    prepareCreateCallCount += 1
    preparedCalendarID = calendarID
    preparedTimeZoneID = timeZoneID
    if let prepareCreateError {
      throw prepareCreateError
    }
  }

  package func prepareDeleteBatch() throws {
    prepareDeleteCallCount += 1
    if let prepareDeleteError {
      throw prepareDeleteError
    }
  }

  package func createExportEvent(_ request: CalendarExportMutation) throws -> String {
    createdRequests.append(request)
    return try createHandler(request)
  }

  package func deleteEvent(_ request: CalendarDeleteMutation) throws -> CalendarDeleteMutationOutcome {
    deletedRequests.append(request)
    return try deleteHandler(request)
  }

  package func commitBatch() throws {
    commitCallCount += 1
    if let commitError {
      throw commitError
    }
  }

  package func discardBatch() {
    discardCallCount += 1
  }
}
