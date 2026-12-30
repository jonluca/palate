import CalendarBatchMutationCore
import Foundation

@MainActor
public struct CalendarEventKitMutationProfilerOrchestrator {
  private typealias SampleError = CalendarEventKitMutationProfilerError

  public init() {}

  public func runSample(
    events: [CalendarEventKitMutationProfilerSemanticEvent],
    strategy: CalendarEventKitMutationProfilerStrategy,
    store: any CalendarEventKitMutationProfilerStore
  ) throws -> CalendarEventKitMutationProfilerSample {
    let limit = CalendarExportMutation.maximumAbsoluteTimestampMilliseconds
    guard !events.isEmpty, events.allSatisfy({
      Double($0.startMilliseconds) >= -limit && Double($0.endMilliseconds) <= limit
        && $0.startMilliseconds <= $0.endMilliseconds
    }) else {
      throw SampleError.invalidSampleDates
    }
    let range = CalendarEventKitMutationProfilerDataset.queryRange(for: events)
    let initialEvents = try store.fetchEvents(in: range)
    guard initialEvents.isEmpty else {
      throw SampleError.calendarNotEmptyBeforeSample(
        eventCount: initialEvents.count
      )
    }

    let createExecution = try store.create(events: events, strategy: strategy)
    let created = try validateIdentifiers(
      createExecution.eventIdentifiers, expectedCount: events.count, phase: "create")
    if strategy == .candidate, !createExecution.identifiersObservedBeforeFinalCommit {
      throw SampleError.candidateIdentifiersNotObservedBeforeCommit
    }
    try validateCommitCount(
      createExecution.commitCount, eventCount: events.count, strategy: strategy, phase: "create")

    let fetchedEvents = try store.fetchEvents(in: range)
    let fetchedIdentifiers = fetchedEvents.map(\.eventIdentifier)
    let fetched = try validateIdentifiers(
      fetchedIdentifiers, expectedCount: events.count, phase: "readback")
    guard created == fetched else {
      throw SampleError.eventIdentifiersChangedAfterCommit(
        created: createExecution.eventIdentifiers, readBack: fetchedIdentifiers)
    }

    // EventKit may reorder rows. Each identifier must still resolve to its own input.
    let expected = Dictionary(uniqueKeysWithValues: zip(createExecution.eventIdentifiers, events))
    let actualDigest = CalendarEventKitMutationProfilerStableDigest.signature(
      for: fetchedEvents.map(\.semanticEvent))
    guard fetchedEvents.allSatisfy({ expected[$0.eventIdentifier] == $0.semanticEvent }) else {
      let expectedDigest = CalendarEventKitMutationProfilerStableDigest.signature(for: events)
      if expectedDigest == actualDigest { throw SampleError.identifierMappingChanged(phase: "readback") }
      throw SampleError.semanticParityMismatch(
        expectedCount: events.count, actualCount: fetchedEvents.count,
        expectedDigest: expectedDigest, actualDigest: actualDigest)
    }

    let deleteExecution = try store.delete(eventIdentifiers: fetchedIdentifiers, strategy: strategy)
    let deleted = try validateIdentifiers(
      deleteExecution.eventIdentifiers, expectedCount: events.count, phase: "delete")
    guard deleted == created else { throw SampleError.identifierMappingChanged(phase: "delete") }
    try validateCommitCount(
      deleteExecution.commitCount, eventCount: events.count, strategy: strategy, phase: "delete")

    let remainingEvents = try store.fetchEvents(in: range)
    guard remainingEvents.isEmpty else {
      throw SampleError.eventsRemainAfterDelete(
        count: remainingEvents.count
      )
    }

    return CalendarEventKitMutationProfilerSample(
      eventCount: events.count,
      strategy: strategy,
      semanticDigest: actualDigest,
      createMilliseconds: createExecution.elapsedMilliseconds,
      deleteMilliseconds: deleteExecution.elapsedMilliseconds,
      createCommitCount: createExecution.commitCount,
      deleteCommitCount: deleteExecution.commitCount
    )
  }

  private func validateIdentifiers(
    _ identifiers: [String],
    expectedCount: Int,
    phase: String
  ) throws -> Set<String> {
    let uniqueIdentifiers = Set(identifiers.lazy.filter { !$0.isEmpty })
    guard identifiers.count == expectedCount, uniqueIdentifiers.count == expectedCount else {
      throw SampleError.invalidEventIdentifiers(
        phase: phase,
        expectedCount: expectedCount,
        actualCount: uniqueIdentifiers.count
      )
    }
    return uniqueIdentifiers
  }

  private func validateCommitCount(
    _ actual: Int,
    eventCount: Int,
    strategy: CalendarEventKitMutationProfilerStrategy,
    phase: String
  ) throws {
    let expected = strategy == .legacy ? eventCount : 1
    guard actual == expected else {
      throw SampleError.unexpectedCommitCount(
        strategy: strategy.rawValue,
        phase: phase,
        expected: expected,
        actual: actual
      )
    }
  }
}
