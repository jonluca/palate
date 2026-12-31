import Testing

@testable import CalendarMatchingCore

@Suite("Photo visit calendar enrichment")
struct CalendarEnrichmentPlanTests {
  private let day = 86_400_000.0

  private func visit(_ index: Int) -> CalendarMatchingVisit {
    let time = Double(index) * day
    return .init(id: String(index), startTimeMs: time, endTimeMs: time)
  }

  @Test("Batching skips long gaps and ignores events found only in newly fetched gaps")
  func sparseVisits() throws {
    let plan = try CalendarEnrichmentPlan(visits: [visit(60), visit(4), visit(1)])
    #expect(plan.batches.count == 2)
    let first = try #require(plan.batches.first)
    #expect(first.windows.count == 2)
    #expect(first.firstWindow(start: day, end: day) == 0)
    #expect(first.firstWindow(start: 2 * day, end: 3 * day) == nil)
    #expect(first.firstWindow(start: day, end: 5 * day) == 0)
    #expect(first.firstWindow(start: 3 * day, end: 4 * day) == 1)
    #expect(first.firstWindow(start: first.range.endDateMs, end: 5 * day) == nil)
    #expect(first.firstWindow(start: 0, end: first.range.startDateMs) == nil)
    let last = try #require(plan.batches.last)
    #expect(last.firstWindow(start: 60 * day, end: 60 * day) == 2)
  }

  @Test("Batches keep EventKit reads small even when daily photos span years")
  func denseVisits() throws {
    let plan = try CalendarEnrichmentPlan(visits: (0...1_500).map(visit))
    let ranges = plan.batches.map(\.range)
    #expect(ranges.first?.startDateMs == -CalendarEnrichmentPlan.buffer)
    #expect(ranges.last?.endDateMs == 1_500 * day + CalendarEnrichmentPlan.buffer)
    #expect(ranges.allSatisfy { $0.endDateMs - $0.startDateMs <= 90 * day })
    #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.endDateMs == $1.startDateMs })
  }

  @Test("A long sparse history takes fewer calls without losing the original windows")
  func sparseHistory() throws {
    let visits = stride(from: 0, to: 4_000, by: 4).map(visit)
    let plan = try CalendarEnrichmentPlan(visits: visits.reversed())
    #expect(plan.batches.count < visits.count / 10)
    #expect(plan.batches.flatMap(\.windows).count == visits.count)
    #expect(try CalendarEnrichmentPlan(visits: []).batches.isEmpty)
  }

  @Test("Progress counts ranges, all visits and the atomic save, including a partial final page",
        arguments: [1, 128, 129, 7_135, 32_000])
  func progress(_ count: Int) throws {
    let plan = try CalendarEnrichmentPlan(visits: (0..<count).map(visit))
    var reports = (0...plan.batches.count).map(plan.reading)
    reports.append(plan.matching(0))
    let size = CalendarEnrichmentPlan.pageSize
    for start in stride(from: 0, to: count, by: size) {
      reports.append(plan.matching(min(start + size, count)))
    }
    #expect(reports.last?.stage == .matching(completed: count, total: count))
    reports.append(plan.saving)
    #expect(reports.first?.fraction == 0)
    #expect(reports.last?.stage == .saving)
    #expect(reports.allSatisfy { $0.fraction >= 0 && $0.fraction <= 0.99 })
    #expect(zip(reports, reports.dropFirst()).allSatisfy { $0.fraction <= $1.fraction })
    #expect(CalendarEnrichmentPlan.finished.fraction == 1)
  }
}
