@preconcurrency import EventKit

@MainActor
public enum ProfilerCalendarAccess {
  public static func currentStatus() -> EKAuthorizationStatus {
    EKEventStore.authorizationStatus(for: .event)
  }

  public static func requestIfNeeded(
    eventStore: EKEventStore, currentStatus status: EKAuthorizationStatus
  ) async throws -> EKAuthorizationStatus {
    guard status == .notDetermined else { return status }
    if #available(macOS 14, iOS 17, *) {
      _ = try await eventStore.requestFullAccessToEvents()
    } else {
      _ = try await eventStore.requestAccess(to: .event)
    }
    return currentStatus()
  }

  public static func name(for status: EKAuthorizationStatus) -> String {
    if #available(macOS 14, iOS 17, *) {
      if status == .fullAccess { return "fullAccess" }
      if status == .writeOnly { return "writeOnly" }
    }
    switch status {
    case .notDetermined: return "notDetermined"
    case .restricted: return "restricted"
    case .denied: return "denied"
    case .authorized: return "authorized"
    default: return "unknown"
    }
  }

  public static func permitsReading(_ status: EKAuthorizationStatus) -> Bool {
    if #available(macOS 14, iOS 17, *) { return status == .fullAccess }
    return status == .authorized
  }

  public static func permitsReadWrite(_ status: EKAuthorizationStatus) -> Bool {
    permitsReading(status)
  }
}
