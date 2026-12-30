struct CalendarBatchMutationProfilerInMemoryStore: Sendable {
  private typealias Dataset = CalendarBatchMutationProfilerDataset
  private var eventsByIdentifier: [String: Dataset.Event]
  private var hasPendingMutations = false
  private(set) var committedMutationCount = 0

  init(initialEvents: [CalendarBatchMutationProfilerDataset.Event]) {
    eventsByIdentifier = Dictionary(uniqueKeysWithValues: initialEvents.lazy.map { ($0.identifier, $0) })
  }

  mutating func create(
    _ request: CalendarBatchMutationProfilerDataset.CreateRequest, commit: Bool
  ) -> CalendarBatchMutationProfilerOutcome {
    let id = "created-event:\(request.clientIdentifier)"
    guard !request.shouldFail, eventsByIdentifier[id] == nil else {
      return .init(phase: .create, requestIdentifier: request.clientIdentifier, eventIdentifier: nil, status: .failed)
    }
    eventsByIdentifier[id] = .init(
      identifier: id, title: request.title,
      startMilliseconds: request.startMilliseconds, endMilliseconds: request.endMilliseconds,
      location: request.location, notes: request.notes)
    recordMutation(commit: commit)
    return .init(phase: .create, requestIdentifier: request.clientIdentifier, eventIdentifier: id, status: .created)
  }

  mutating func delete(
    _ request: CalendarBatchMutationProfilerDataset.DeleteRequest, commit: Bool
  ) -> CalendarBatchMutationProfilerOutcome {
    let status: CalendarBatchMutationProfilerOutcome.Status
    if request.shouldFail {
      status = .failed
    } else if eventsByIdentifier.removeValue(forKey: request.eventIdentifier) != nil {
      recordMutation(commit: commit)
      status = .deleted
    } else {
      status = .alreadyAbsent
    }
    return .init(
      phase: .delete, requestIdentifier: request.requestIdentifier,
      eventIdentifier: request.eventIdentifier, status: status)
  }

  private mutating func recordMutation(commit: Bool) {
    if commit {
      precondition(!hasPendingMutations)
      committedMutationCount += 1
    } else {
      hasPendingMutations = true
    }
  }

  mutating func commitStagedMutations() -> Int {
    guard hasPendingMutations else { return 0 }
    hasPendingMutations = false
    committedMutationCount += 1
    return 1
  }

  func committedEvents() -> [String: CalendarBatchMutationProfilerDataset.Event] {
    precondition(!hasPendingMutations)
    return eventsByIdentifier
  }
}
