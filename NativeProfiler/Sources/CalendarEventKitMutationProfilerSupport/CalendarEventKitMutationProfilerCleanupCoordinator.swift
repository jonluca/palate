import Foundation

@MainActor
public enum CalendarEventKitMutationProfilerCleanupCoordinator {
  public static func finish<Value>(
    benchmarkResult: Result<Value, Error>,
    cleanupActiveEvents: () throws -> Void,
    cleanupTemporaryCalendar: () throws -> Void
  ) throws -> Value {
    var failures: [String] = []
    do { try cleanupActiveEvents() } catch {
      failures.append("Active events (\(error.localizedDescription))")
    }
    do { try cleanupTemporaryCalendar() } catch {
      failures.append("Temporary calendar (\(error.localizedDescription))")
    }
    guard !failures.isEmpty else { return try benchmarkResult.get() }
    let cleanup = failures.joined(separator: ". ")
    if case .failure(let error) = benchmarkResult {
      throw CalendarEventKitMutationProfilerError.temporaryCalendarAndBenchmarkFailed(
        benchmark: error.localizedDescription, cleanup: cleanup)
    }
    throw CalendarEventKitMutationProfilerError.temporaryCalendarCleanupFailed(cleanup)
  }
}
