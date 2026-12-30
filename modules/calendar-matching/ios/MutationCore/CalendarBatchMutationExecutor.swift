import Foundation

public final class CalendarBatchMutationExecutor<Backend: CalendarBatchMutationBackend> {
  private let makeBackend: () -> Backend

  public init(makeBackend: @escaping () -> Backend) {
    self.makeBackend = makeBackend
  }

  public func createExportEvents(
    calendarID: String,
    timeZoneID: String,
    requests: [CalendarExportMutation]
  ) throws -> [CalendarMutationResult] {
    try execute(
      requests, prepare: { try $0.prepareCreateBatch(calendarID: calendarID, timeZoneID: timeZoneID) }
    ) { backend, request in
      (.created, try backend.createExportEvent(request))
    }
  }

  public func deleteEvents(
    requests: [CalendarDeleteMutation]
  ) throws -> [CalendarMutationResult] {
    try execute(requests, prepare: { try $0.prepareDeleteBatch() }) { backend, request in
      let outcome = try backend.deleteEvent(request)
      return (outcome == .deleted ? .deleted : .alreadyAbsent, request.eventID)
    }
  }

  private func execute<Request: CalendarBatchRequest>(
    _ requests: [Request],
    prepare: (Backend) throws -> Void,
    stage: (Backend, Request) throws -> (CalendarMutationStatus, String)
  ) throws -> [CalendarMutationResult] {
    try CalendarBatchMutationValidator.validateUniqueRequestIDs(requests.lazy.map(\.requestID))

    // The first valid request prepares the backend. Share a preflight failure across
    // valid requests and keep each malformed request's own validation error.
    lazy var batch = Result {
      let backend = self.makeBackend()
      try prepare(backend)
      return backend
    }
    var staged = false
    var results = requests.enumerated().map { index, request in
      do {
        try request.validate()
        let (status, eventID) = try stage(batch.get(), request)
        if status != .alreadyAbsent { staged = true }
        return CalendarMutationResult(
          inputIndex: index, requestID: request.requestID, status: status, eventID: eventID,
          errorCode: nil, errorMessage: nil)
      } catch {
        return failureResult(inputIndex: index, requestID: request.requestID, error: error)
      }
    }

    guard staged, case .success(let backend) = batch else { return results }
    do {
      try backend.commitBatch()
    } catch {
      backend.discardBatch()
      for index in results.indices {
        let result = results[index]
        guard result.status == .created || result.status == .deleted else { continue }
        results[index] = failureResult(inputIndex: index, requestID: result.requestID, error: error)
      }
    }
    return results
  }

  private func failureResult(
    inputIndex: Int,
    requestID: String,
    error: Error
  ) -> CalendarMutationResult {
    let errorCode =
      (error as? any CalendarMutationCodedError)?.calendarMutationCode
      ?? "ERR_CALENDAR_MUTATION_FAILED"
    let errorMessage =
      (error as? any LocalizedError)?.errorDescription
      ?? error.localizedDescription
    return CalendarMutationResult(
      inputIndex: inputIndex,
      requestID: requestID,
      status: .failed,
      eventID: nil,
      errorCode: errorCode,
      errorMessage: errorMessage
    )
  }
}
