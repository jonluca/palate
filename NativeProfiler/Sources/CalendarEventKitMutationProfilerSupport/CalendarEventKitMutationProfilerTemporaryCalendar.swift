@preconcurrency import EventKit
import Foundation

@MainActor
public final class CalendarEventKitMutationProfilerTemporaryCalendar {
  public let calendar: EKCalendar
  public let calendarIdentifier: String
  public let sourceType: String

  private let eventStore: EKEventStore
  private let identity: Identity

  private struct Identity {
    let sourceID: String
    let title: String

    func matches(_ calendar: EKCalendar) -> Bool {
      calendar.title == title && calendar.source?.sourceIdentifier == sourceID
    }
  }

  private init(eventStore: EKEventStore, calendar: EKCalendar, identity: Identity, type: EKSourceType) {
    self.eventStore = eventStore
    self.calendar = calendar
    self.identity = identity
    calendarIdentifier = calendar.calendarIdentifier
    sourceType = Self.sourceTypeName(type)
  }

  public static func create(
    eventStore: EKEventStore
  ) throws -> CalendarEventKitMutationProfilerTemporaryCalendar {
    let candidates = sourceCandidateIdentifiers(eventStore: eventStore)
    for sourceID in candidates {
      guard let source = eventStore.source(withIdentifier: sourceID), isEligible(source.sourceType),
        visibleWritableSourceIdentifiers(eventStore: eventStore).contains(sourceID)
      else { continue }

      let identity = Identity(
        sourceID: sourceID, title: "Palate EventKit Mutation Profiler \(UUID().uuidString)")
      let calendar = EKCalendar(for: .event, eventStore: eventStore)
      calendar.title = identity.title
      calendar.source = source
      do {
        try eventStore.saveCalendar(calendar, commit: true)
      } catch {
        try removePersistedCalendar(
          calendar.calendarIdentifier, identity: identity, in: eventStore, required: false)
        continue
      }

      let identifier = calendar.calendarIdentifier
      guard !identifier.isEmpty else {
        try removePersistedCalendar(identifier, identity: identity, in: eventStore)
        throw CalendarEventKitMutationProfilerError.temporaryCalendarIdentifierUnavailable
      }
      guard let persisted = eventStore.calendar(withIdentifier: identifier),
        persisted.calendarIdentifier == identifier, identity.matches(persisted), writable(persisted),
        eventStore.calendars(for: .event).contains(where: { $0.calendarIdentifier == identifier })
      else {
        try removePersistedCalendar(identifier, identity: identity, in: eventStore)
        continue
      }
      return Self(eventStore: eventStore, calendar: persisted, identity: identity, type: source.sourceType)
    }
    throw CalendarEventKitMutationProfilerError.noWritableCalendarSource(attemptedSourceCount: candidates.count)
  }

  public func remove() throws {
    try Self.removePersistedCalendar(calendarIdentifier, identity: identity, in: eventStore)
  }

  private static func writable(_ calendar: EKCalendar) -> Bool {
    calendar.allowedEntityTypes.contains(.event) && calendar.allowsContentModifications
      && !calendar.isImmutable && !calendar.isSubscribed
  }

  private static func sourceCandidateIdentifiers(eventStore: EKEventStore) -> [String] {
    let visible = visibleWritableSourceIdentifiers(eventStore: eventStore)
    let defaultID = eventStore.defaultCalendarForNewEvents.flatMap {
      writable($0) ? $0.source?.sourceIdentifier : nil
    }
    return CalendarEventKitMutationProfilerSourcePlan.orderedIdentifiers(
      from: eventStore.sources.map { source in
        .init(
          identifier: source.sourceIdentifier, isEligibleType: isEligible(source.sourceType),
          isLocal: source.sourceType == .local,
          hasVisibleWritableCalendar: visible.contains(source.sourceIdentifier),
          isDefault: source.sourceIdentifier == defaultID)
      })
  }

  private static func visibleWritableSourceIdentifiers(eventStore: EKEventStore) -> Set<String> {
    Set(eventStore.calendars(for: .event).compactMap {
      writable($0) ? $0.source?.sourceIdentifier : nil
    })
  }

  private static func removePersistedCalendar(
    _ identifier: String, identity: Identity, in eventStore: EKEventStore, required: Bool = true
  ) throws {
    // A failed save can leave a calendar with no identifier. Only the exact source
    // and unique title from this attempt are eligible for cleanup.
    func lookup() -> EKCalendar? {
      if !identifier.isEmpty { return eventStore.calendar(withIdentifier: identifier) }
      return eventStore.calendars(for: .event).first(where: identity.matches)
    }
    try CalendarEventKitMutationProfilerVerifiedCalendarCleanup.run(
      identifier: identifier, initialPresenceRequirement: required ? .required : .bestEffort,
      reset: { eventStore.reset() },
      removePersistedCalendarIfPresent: {
        guard let persisted = lookup() else { return }
        guard identity.matches(persisted) else {
          throw CalendarEventKitMutationProfilerError.temporaryCalendarCleanupLookupFailed(
            identifier: identifier)
        }
        try eventStore.removeCalendar(persisted, commit: true)
      },
      persistedCalendarIsPresent: { lookup() != nil })
  }

  private static func isEligible(_ sourceType: EKSourceType) -> Bool {
    switch sourceType {
    case .birthdays, .subscribed:
      return false
    default:
      return true
    }
  }

  private static func sourceTypeName(_ sourceType: EKSourceType) -> String {
    switch sourceType {
    case .local:
      return "local"
    case .exchange:
      return "exchange"
    case .calDAV:
      return "calDAV"
    case .mobileMe:
      return "mobileMe"
    case .subscribed:
      return "subscribed"
    case .birthdays:
      return "birthdays"
    @unknown default:
      return "unknown"
    }
  }
}
