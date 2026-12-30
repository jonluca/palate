import EventKit
import Foundation

#if SWIFT_PACKAGE
  import CalendarBatchMutationCore
#endif

public final class CalendarEventKitMutationBackend: CalendarBatchMutationBackend {
  private let eventStore: EKEventStore
  private let deletionCalendarID: String?
  private let singleEventsOnly: Bool
  private var destination: (calendar: EKCalendar, timeZone: TimeZone)?

  public convenience init(eventStore: EKEventStore = EKEventStore()) {
    self.init(eventStore: eventStore, singleEventsOnly: false)
  }

  public init(
    eventStore: EKEventStore, restrictingDeletesTo calendarID: String? = nil, singleEventsOnly: Bool
  ) {
    self.eventStore = eventStore
    deletionCalendarID = calendarID
    self.singleEventsOnly = singleEventsOnly
  }

  public func prepareCreateBatch(calendarID: String, timeZoneID: String) throws {
    destination = nil
    try requireCalendarAccess()
    guard let calendar = eventStore.calendar(withIdentifier: calendarID) else {
      throw CalendarEventKitMutationError.calendarNotFound(calendarID)
    }
    guard !calendar.allowedEntityTypes.isDisjoint(with: .event) else {
      throw CalendarEventKitMutationError.invalidCalendarType(calendarID)
    }
    guard let timeZone = TimeZone(identifier: timeZoneID) else {
      throw CalendarEventKitMutationError.invalidTimeZone(timeZoneID)
    }
    guard calendar.allowsContentModifications else {
      throw CalendarEventKitMutationError.calendarNotWritable(calendarID)
    }

    destination = (calendar, timeZone)
  }

  public func prepareDeleteBatch() throws {
    destination = nil
    try requireCalendarAccess()
  }

  public func createExportEvent(_ request: CalendarExportMutation) throws -> String {
    guard let destination else {
      throw CalendarEventKitMutationError.backendNotPrepared
    }

    let event = EKEvent(eventStore: eventStore)
    event.calendar = destination.calendar
    event.title = request.title
    event.startDate = Date(timeIntervalSince1970: request.startMs / 1_000)
    event.endDate = Date(timeIntervalSince1970: request.endMs / 1_000)
    event.location = request.location
    event.notes = request.notes
    event.timeZone = destination.timeZone
    event.isAllDay = false
    event.alarms = []
    event.recurrenceRules = nil
    event.availability = .notSupported

    do {
      try eventStore.save(event, span: .thisEvent, commit: false)
    } catch {
      throw CalendarEventKitMutationError.eventSaveFailed(error.localizedDescription)
    }
    return event.calendarItemIdentifier
  }

  public func deleteEvent(
    _ request: CalendarDeleteMutation
  ) throws -> CalendarDeleteMutationOutcome {
    guard
      let event = event(
        withIdentifier: request.eventID,
        instanceStartMs: request.instanceStartMs
      )
    else {
      return .alreadyAbsent
    }

    if let deletionCalendarID, event.calendar?.calendarIdentifier != deletionCalendarID {
      throw CalendarEventKitMutationError.eventDeleteFailed("The event is outside the selected calendar.")
    }
    if singleEventsOnly && (event.hasRecurrenceRules || event.isDetached) {
      throw CalendarEventKitMutationError.eventDeleteFailed("The event is now part of a series.")
    }
    let span: EKSpan = request.futureEvents ? .futureEvents : .thisEvent
    do {
      try eventStore.remove(event, span: span, commit: false)
    } catch {
      throw CalendarEventKitMutationError.eventDeleteFailed(error.localizedDescription)
    }
    return .deleted
  }

  public func commitBatch() throws {
    do {
      try eventStore.commit()
    } catch {
      throw CalendarEventKitMutationError.batchCommitFailed(error.localizedDescription)
    }
  }

  public func discardBatch() {
    destination = nil
    eventStore.reset()
  }

  private func requireCalendarAccess() throws {
    let status = EKEventStore.authorizationStatus(for: .event)
    if #available(iOS 17.0, macOS 14.0, *) {
      guard status == .fullAccess else {
        throw CalendarEventKitMutationError.accessRequired(status: status.rawValue)
      }
    } else {
      guard status == .authorized else {
        throw CalendarEventKitMutationError.accessRequired(status: status.rawValue)
      }
    }
  }

  private func event(withIdentifier eventID: String, instanceStartMs: Double?) -> EKEvent? {
    guard let firstEvent = eventStore.calendarItem(withIdentifier: eventID) as? EKEvent else {
      return nil
    }
    guard let instanceStartMs else {
      return firstEvent
    }

    let instanceStart = Date(timeIntervalSince1970: instanceStartMs / 1_000)
    if firstEvent.startDate == instanceStart {
      return firstEvent
    }

    guard let calendar = firstEvent.calendar else { return nil }
    // The requested occurrence must start at this exact instant.
    let predicate = eventStore.predicateForEvents(
      withStart: instanceStart.addingTimeInterval(-1),
      end: instanceStart.addingTimeInterval(1),
      calendars: [calendar]
    )
    return eventStore.events(matching: predicate).first { candidate in
      candidate.calendarItemIdentifier == firstEvent.calendarItemIdentifier
        && candidate.startDate == instanceStart
    }
  }
}
