import Testing

@testable import CalendarMatchingCore

@Suite("Calendar matcher overlap boundaries")
struct CalendarMatcherOverlapTests {
  private typealias Fixtures = CalendarMatchingTestFixtures

  @Test("An event touching the start must extend into the visit", arguments: [0.0, 0.5, 100])
  func strictStart(buffer: Double) {
    let visit = Fixtures.visit()
    let boundary = visit.startTimeMs - buffer
    let edge = Fixtures.event(id: "edge", startDateMs: 500, endDateMs: boundary)
    let inside = Fixtures.event(id: "inside", startDateMs: 500, endDateMs: boundary + 1)
    #expect(Fixtures.match(event: edge, visit: visit, bufferMilliseconds: buffer) == nil)
    #expect(Fixtures.match(event: inside, visit: visit, bufferMilliseconds: buffer)?.event == inside)
  }

  @Test("An event touching the end must start inside the visit", arguments: [0.0, 0.5, 100])
  func strictEnd(buffer: Double) {
    let visit = Fixtures.visit()
    let boundary = visit.endTimeMs + buffer
    let edge = Fixtures.event(id: "edge", startDateMs: boundary, endDateMs: 2_500)
    let inside = Fixtures.event(id: "inside", startDateMs: boundary - 1, endDateMs: 2_500)
    #expect(Fixtures.match(event: edge, visit: visit, bufferMilliseconds: buffer) == nil)
    #expect(Fixtures.match(event: inside, visit: visit, bufferMilliseconds: buffer)?.event == inside)
  }

  @Test("A long event survives intervening expired events, invalid dates and unsorted visits")
  func nestedIntervals() {
    let long = Fixtures.event(id: "long", startDateMs: 0, endDateMs: 20_000)
    let visits = [
      Fixtures.visit(id: "late", startTimeMs: 18_000, endTimeMs: 19_000),
      Fixtures.visit(id: "bad", startTimeMs: .nan),
      Fixtures.visit(id: "early", startTimeMs: 10, endTimeMs: 20),
    ]
    var events = (1...100).map {
      Fixtures.event(id: "short-\($0)", startDateMs: Double($0 + 100), endDateMs: Double($0 + 200))
    }
    events.append(Fixtures.event(id: "bad", title: "Dinner", startDateMs: .nan))
    events.append(long)
    let matches = CalendarMatchingTestFixtures.match(visits: visits, events: events, bufferMilliseconds: 0)
    #expect(matches.map(\.visitId) == ["late", "early"])
    #expect(matches.map(\.event) == [long, long])
  }
}
