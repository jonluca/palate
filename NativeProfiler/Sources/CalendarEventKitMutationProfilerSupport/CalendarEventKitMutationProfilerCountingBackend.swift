import CalendarBatchMutationCore

final class CalendarEventKitMutationProfilerCountingBackend<
  Backend: CalendarBatchMutationBackend
>: CalendarBatchMutationBackend {
  private let backend: Backend

  private(set) var commitCallCount = 0
  private var createdEventIdentifiers: [String] = []
  private(set) var createdEventIdentifiersAtCommit: [String]?

  init(backend: Backend) {
    self.backend = backend
  }

  func prepareCreateBatch(calendarID: String, timeZoneID: String) throws {
    try backend.prepareCreateBatch(calendarID: calendarID, timeZoneID: timeZoneID)
  }

  func prepareDeleteBatch() throws {
    try backend.prepareDeleteBatch()
  }

  func createExportEvent(_ request: CalendarExportMutation) throws -> String {
    let identifier = try backend.createExportEvent(request)
    createdEventIdentifiers.append(identifier)
    return identifier
  }

  func deleteEvent(_ request: CalendarDeleteMutation) throws -> CalendarDeleteMutationOutcome {
    try backend.deleteEvent(request)
  }

  func commitBatch() throws {
    commitCallCount += 1
    createdEventIdentifiersAtCommit = createdEventIdentifiers
    try backend.commitBatch()
  }

  func discardBatch() {
    backend.discardBatch()
  }
}
