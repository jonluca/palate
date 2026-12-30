import CalendarBatchMutationCore
import Foundation

@MainActor
final class CalendarEventKitMutationProfilerProductionCandidate<
  Backend: CalendarBatchMutationBackend
> {
  private let calendarIdentifier: String
  private let timeZoneIdentifier: String
  private let makeBackend: () -> Backend

  init(
    calendarIdentifier: String,
    timeZoneIdentifier: String = "UTC",
    makeBackend: @escaping () -> Backend
  ) {
    self.calendarIdentifier = calendarIdentifier
    self.timeZoneIdentifier = timeZoneIdentifier
    self.makeBackend = makeBackend
  }

  func create(
    events: [CalendarEventKitMutationProfilerSemanticEvent]
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    let requests = events.enumerated().map { index, event in
      CalendarExportMutation(
        requestID: "eventkit-profiler-create-\(index)",
        title: event.title,
        startMs: Double(event.startMilliseconds),
        endMs: Double(event.endMilliseconds),
        location: event.location,
        notes: event.notes
      )
    }
    return try execute(success: .created, count: requests.count) { executor in
      try executor.createExportEvents(
        calendarID: calendarIdentifier, timeZoneID: timeZoneIdentifier, requests: requests)
    }
  }

  func delete(
    eventIdentifiers: [String]
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    let requests = eventIdentifiers.enumerated().map { index, identifier in
      CalendarDeleteMutation(
        requestID: "eventkit-profiler-delete-\(index)",
        eventID: identifier,
        instanceStartMs: nil,
        futureEvents: false
      )
    }
    return try execute(success: .deleted, count: requests.count) { executor in
      try executor.deleteEvents(requests: requests)
    }
  }

  private typealias CountingBackend = CalendarEventKitMutationProfilerCountingBackend<Backend>

  private func execute(
    success: CalendarMutationStatus,
    count: Int,
    perform: (CalendarBatchMutationExecutor<CountingBackend>) throws -> [CalendarMutationResult]
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    var countingBackend: CountingBackend?
    let executor = CalendarBatchMutationExecutor {
      let backend = CountingBackend(backend: self.makeBackend())
      countingBackend = backend
      return backend
    }
    let start = DispatchTime.now().uptimeNanoseconds
    let results = try perform(executor)
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    let identifiers = results.compactMap { $0.status == success ? $0.eventID : nil }
    return CalendarEventKitMutationProfilerMutationExecution(
      elapsedMilliseconds: Double(elapsed) / 1_000_000,
      commitCount: countingBackend?.commitCallCount ?? 0,
      eventIdentifiers: identifiers,
      identifiersObservedBeforeFinalCommit: success == .created && identifiers.count == count
        && countingBackend?.createdEventIdentifiersAtCommit == identifiers
    )
  }
}
