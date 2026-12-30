import Foundation
import Testing

@testable import CalendarLibraryProfilerSupport

@MainActor
@Suite("Calendar library profiler without EventKit access")
struct CalendarLibraryProfilerRunnerTests {
  @Test("Reference and production alternate across warmups, and only timed samples are reported")
  func order() throws {
    let arguments = try CalendarLibraryProfilerArguments(iterations: 2, warmupIterations: 1)
    var order: [CalendarLibraryFetchStrategy] = []
    let report = try CalendarLibraryProfilerRunner().benchmark(
      arguments: arguments, authorizationName: "fixture", calendarCount: 1
    ) { strategy in
      order.append(strategy)
      return .init(windowCount: 1, rawEventCount: 0, uniqueEventIdentities: [])
    }
    let reference = CalendarLibraryFetchStrategy.reference(windowDays: arguments.referenceWindowDays)
    #expect(order == [.production, reference, reference, .production, .production, reference, reference, .production])
    #expect(report.timings.productionSamplesMilliseconds.count == 2)
    #expect(report.timings.referenceSamplesMilliseconds.count == 2)
  }

  @Test("Changed events invalidate warmups, including a change with the same event count")
  func stability() throws {
    let arguments = try CalendarLibraryProfilerArguments(iterations: 1, warmupIterations: 1)
    var count = 0
    #expect(throws: CalendarLibraryProfilerError.self) {
      try CalendarLibraryProfilerRunner().benchmark(
        arguments: arguments, authorizationName: "fixture", calendarCount: 1
      ) { _ in
        count += 1
        let identity = CalendarLibraryEventIdentity(
          calendarItemIdentifier: "event", startDateMilliseconds: count == 3 ? 2 : 1, endDateMilliseconds: 10)
        return .init(windowCount: 1, rawEventCount: 1, uniqueEventIdentities: [identity])
      }
    }
    #expect(count == 3)
  }

  @Test("Malformed event dates and out-of-range anchors are rejected")
  func dates() async throws {
    let now = Date(timeIntervalSince1970: 0)
    let invalid = Date(timeIntervalSince1970: .infinity)
    #expect(CalendarLibraryEventIdentity(identifier: "event", start: nil, end: now) == nil)
    #expect(CalendarLibraryEventIdentity(identifier: "event", start: now, end: invalid) == nil)
    await #expect(throws: CalendarLibraryProfilerError.invalidRange) {
      try await CalendarLibraryProfilerRunner().run(arguments: .init(), anchorDate: invalid)
    }
  }
}
