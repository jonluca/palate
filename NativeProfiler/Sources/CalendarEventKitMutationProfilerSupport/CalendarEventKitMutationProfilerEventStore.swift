import CalendarEventKitMutationAdapter
@preconcurrency import EventKit
import Foundation

@MainActor
public final class CalendarEventKitMutationProfilerEventStore:
  CalendarEventKitMutationProfilerStore
{
  private let eventStore: EKEventStore
  private let calendarIdentifier: String
  private let productionCandidate:
    CalendarEventKitMutationProfilerProductionCandidate<CalendarEventKitMutationBackend>
  private var activeEventIdentifiers: Set<String> = []

  public init(eventStore: EKEventStore, calendar: EKCalendar) {
    let calendarIdentifier = calendar.calendarIdentifier
    self.eventStore = eventStore
    self.calendarIdentifier = calendarIdentifier
    productionCandidate = CalendarEventKitMutationProfilerProductionCandidate(
      calendarIdentifier: calendarIdentifier,
      makeBackend: {
        CalendarEventKitMutationBackend(
          eventStore: eventStore, restrictingDeletesTo: calendarIdentifier, singleEventsOnly: true)
      }
    )
  }

  public func create(
    events: [CalendarEventKitMutationProfilerSemanticEvent],
    strategy: CalendarEventKitMutationProfilerStrategy
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    switch strategy {
    case .legacy:
      return try createLegacyEvents(events)
    case .candidate:
      let execution = try productionCandidate.create(events: events)
      activeEventIdentifiers.formUnion(execution.eventIdentifiers)
      return execution
    }
  }

  public func fetchEvents(
    in range: DateInterval
  ) throws -> [CalendarEventKitMutationProfilerEventSnapshot] {
    let predicate = eventStore.predicateForEvents(
      withStart: range.start, end: range.end, calendars: [try requiredCalendar()])
    return try eventStore.events(matching: predicate).map { event in
      CalendarEventKitMutationProfilerEventSnapshot(
        eventIdentifier: event.calendarItemIdentifier,
        semanticEvent: CalendarEventKitMutationProfilerSemanticEvent(
          title: event.title ?? "",
          startMilliseconds: try milliseconds(for: event.startDate),
          endMilliseconds: try milliseconds(for: event.endDate),
          location: event.location ?? "",
          notes: event.notes ?? "",
          isAllDay: event.isAllDay
        )
      )
    }
  }

  public func delete(
    eventIdentifiers: [String],
    strategy: CalendarEventKitMutationProfilerStrategy
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    guard activeEventIdentifiers.isSuperset(of: eventIdentifiers) else {
      throw CalendarEventKitMutationProfilerError.identifierMappingChanged(phase: "delete")
    }
    switch strategy {
    case .legacy:
      return try deleteLegacyEvents(eventIdentifiers)
    case .candidate:
      let execution = try productionCandidate.delete(eventIdentifiers: eventIdentifiers)
      activeEventIdentifiers.subtract(execution.eventIdentifiers)
      return execution
    }
  }

  public func cleanupActiveEvents() throws {
    var failedIdentifiers = Set<String>()
    var failureMessages: [String] = []
    var hasChanges = false
    for identifier in activeEventIdentifiers {
      do {
        guard let event = try activeEvent(identifier) else { continue }
        try eventStore.remove(event, span: .thisEvent, commit: false)
        hasChanges = true
      } catch {
        if !identifier.isEmpty, eventStore.calendarItem(withIdentifier: identifier) == nil {
          continue
        }
        failedIdentifiers.insert(identifier)
        failureMessages.append(error.localizedDescription)
      }
    }

    if hasChanges {
      do {
        try eventStore.commit()
      } catch {
        eventStore.reset()
        throw CalendarEventKitMutationProfilerError.activeEventCleanupFailed(
          messages: ["commit: \(error.localizedDescription)"]
        )
      }
    }

    activeEventIdentifiers = failedIdentifiers
    guard failureMessages.isEmpty else {
      throw CalendarEventKitMutationProfilerError.activeEventCleanupFailed(
        messages: failureMessages
      )
    }
  }

  private func createLegacyEvents(
    _ events: [CalendarEventKitMutationProfilerSemanticEvent]
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    let calendar = try requiredCalendar()
    var identifiers: [String] = []
    identifiers.reserveCapacity(events.count)
    let start = DispatchTime.now().uptimeNanoseconds

    for semanticEvent in events {
      let event = makeEvent(from: semanticEvent, calendar: calendar)
      try eventStore.save(event, span: .thisEvent, commit: true)
      let identifier = event.calendarItemIdentifier
      activeEventIdentifiers.insert(identifier)
      identifiers.append(identifier)
    }

    let end = DispatchTime.now().uptimeNanoseconds
    return CalendarEventKitMutationProfilerMutationExecution(
      elapsedMilliseconds: Double(end - start) / 1_000_000,
      commitCount: events.count,
      eventIdentifiers: identifiers,
      identifiersObservedBeforeFinalCommit: false
    )
  }

  private func activeEvent(_ identifier: String) throws -> EKEvent? {
    guard !identifier.isEmpty else {
      throw CalendarEventKitMutationProfilerError.eventIdentifierLookupFailed(identifier: identifier)
    }
    guard let item = eventStore.calendarItem(withIdentifier: identifier) else { return nil }
    guard let event = item as? EKEvent, event.calendar?.calendarIdentifier == calendarIdentifier else {
      throw CalendarEventKitMutationProfilerError.eventIdentifierLookupFailed(identifier: identifier)
    }
    return event
  }

  private func requiredCalendar() throws -> EKCalendar {
    guard let calendar = eventStore.calendar(withIdentifier: calendarIdentifier) else {
      throw CalendarEventKitMutationProfilerError.temporaryCalendarUnavailable(
        identifier: calendarIdentifier
      )
    }
    return calendar
  }

  private func deleteLegacyEvents(
    _ eventIdentifiers: [String]
  ) throws -> CalendarEventKitMutationProfilerMutationExecution {
    let start = DispatchTime.now().uptimeNanoseconds
    for identifier in eventIdentifiers {
      guard let event = try activeEvent(identifier) else {
        throw CalendarEventKitMutationProfilerError.eventIdentifierLookupFailed(
          identifier: identifier
        )
      }
      try eventStore.remove(event, span: .thisEvent, commit: true)
      activeEventIdentifiers.remove(identifier)
    }
    let end = DispatchTime.now().uptimeNanoseconds
    return CalendarEventKitMutationProfilerMutationExecution(
      elapsedMilliseconds: Double(end - start) / 1_000_000,
      commitCount: eventIdentifiers.count,
      eventIdentifiers: eventIdentifiers,
      identifiersObservedBeforeFinalCommit: false
    )
  }

  private func makeEvent(
    from semanticEvent: CalendarEventKitMutationProfilerSemanticEvent,
    calendar: EKCalendar
  ) -> EKEvent {
    let event = EKEvent(eventStore: eventStore)
    event.calendar = calendar
    event.title = semanticEvent.title
    event.startDate = semanticEvent.startDate
    event.endDate = semanticEvent.endDate
    event.location = semanticEvent.location
    event.notes = semanticEvent.notes
    event.isAllDay = semanticEvent.isAllDay
    return event
  }

  private func milliseconds(for date: Date?) throws -> Int64 {
    guard let date, let value = Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded()) else {
      throw CalendarEventKitMutationProfilerError.invalidSampleDates
    }
    return value
  }
}
