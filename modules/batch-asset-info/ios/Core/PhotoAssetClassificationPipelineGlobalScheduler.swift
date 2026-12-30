import Foundation

struct PhotoAssetClassificationPipelineGlobalScheduler: Sendable {
  private(set) var activeSessionID: UUID?
  private(set) var pendingSessionIDs: ArraySlice<UUID> = []

  mutating func enqueue(sessionID: UUID) -> UUID? {
    guard activeSessionID == nil else {
      pendingSessionIDs.append(sessionID)
      return nil
    }
    activeSessionID = sessionID
    return sessionID
  }

  mutating func finish(sessionID: UUID) -> UUID? {
    guard activeSessionID == sessionID else {
      return nil
    }
    activeSessionID = pendingSessionIDs.popFirst()
    return activeSessionID
  }

  mutating func cancel(sessionIDs: Set<UUID>) -> (
    activeSessionID: UUID?,
    pendingSessionIDs: [UUID]
  ) {
    let activeCancellation = activeSessionID.flatMap { sessionIDs.contains($0) ? $0 : nil }
    var pendingCancellations: [UUID] = []
    pendingSessionIDs.removeAll { id in
      guard sessionIDs.contains(id) else { return false }
      pendingCancellations.append(id)
      return true
    }
    return (activeCancellation, pendingCancellations)
  }
}
