public enum CalendarVisitEventQueryWindowPlanner {
  private typealias PlanningError = CalendarVisitEventQueryWindowPlannerError

  public static func windows(
    visits: [CalendarMatchingVisit],
    bufferMilliseconds: Double,
    coalescingGapMilliseconds: Double
  ) throws -> [CalendarEventQueryWindow] {
    guard bufferMilliseconds.isFinite, bufferMilliseconds >= 0 else {
      throw PlanningError.invalidBufferMilliseconds(bufferMilliseconds)
    }
    guard coalescingGapMilliseconds.isFinite, coalescingGapMilliseconds >= 0 else {
      throw PlanningError.invalidCoalescingGapMilliseconds(coalescingGapMilliseconds)
    }

    var intervals = try visits.map { try bufferedInterval(for: $0, buffer: bufferMilliseconds) }
    intervals.sort { $0.startDateMs < $1.startDateMs }
    guard let first = intervals.first else { return [] }
    var result: [CalendarEventQueryWindow] = []
    var start = first.startDateMs
    var end = first.endDateMs
    for interval in intervals.dropFirst() {
      // Compare the gap directly, even for thresholds much larger than the date range.
      if interval.startDateMs - end > coalescingGapMilliseconds {
        CalendarEventQueryWindowPlanner.append(start: start, end: end, to: &result)
        start = interval.startDateMs
      }
      end = max(end, interval.endDateMs)
    }
    CalendarEventQueryWindowPlanner.append(start: start, end: end, to: &result)
    return result
  }

  private static func bufferedInterval(
    for visit: CalendarMatchingVisit, buffer: Double
  ) throws -> CalendarEventQueryWindow {
    guard CalendarMatchingTimestamp.isSupported(visit.startTimeMs),
      CalendarMatchingTimestamp.isSupported(visit.endTimeMs),
      visit.endTimeMs >= visit.startTimeMs
    else {
      throw PlanningError.invalidVisitRange(
        visitID: visit.id, startTimeMs: visit.startTimeMs, endTimeMs: visit.endTimeMs)
    }

    // Check headroom too. Fractional buffers can round back to the TimeClip boundary.
    let limit = CalendarMatchingTimestamp.maximumAbsoluteMilliseconds
    let start = visit.startTimeMs - buffer
    let end = visit.endTimeMs + buffer
    guard buffer <= visit.startTimeMs + limit, CalendarMatchingTimestamp.isSupported(start) else {
      throw PlanningError.bufferedStartOutsideSupportedRange(visitID: visit.id)
    }
    guard buffer <= limit - visit.endTimeMs, CalendarMatchingTimestamp.isSupported(end) else {
      throw PlanningError.bufferedEndOutsideSupportedRange(visitID: visit.id)
    }
    return CalendarEventQueryWindow(startDateMs: start, endDateMs: end)
  }
}
