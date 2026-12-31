import Testing

@testable import CalendarMatchingCore

@Suite("Calendar matcher eligibility")
struct CalendarMatcherEligibilityTests {
  @Test("All-day, travel, lodging, and placeholder events are ineligible")
  func ineligibleEvents() {
    #expect(!CalendarMatchingEventEvaluator.isEligible(
      CalendarMatchingTestFixtures.event(id: "all-day", isAllDay: true)))
    for title in ["✈️ Flight to Paris", "🛳 Cruise", "Airbnb Check-in", "Untitled Event",
      "\u{FEFF}custom\u{FEFF}", "check\u{FEFF}in"]
    {
      #expect(!CalendarMatchingEventEvaluator.isEligible(
        CalendarMatchingTestFixtures.event(id: "invalid", title: title)))
    }
    for title in ["check\u{0085}in", "Dinner at Lilia", "🍽️ Dinner at Lilia", "☕️ Breakfast"] {
      #expect(CalendarMatchingEventEvaluator.isEligible(
        CalendarMatchingTestFixtures.event(id: "valid", title: title)))
    }
    #expect(CalendarTitleCleaner.cleanEventTitle("🍽️ Dinner at Lilia") == "Lilia")
  }

  @Test("Empty visits or events return no matches")
  func emptyInputs() {
    let visit = CalendarMatchingTestFixtures.visit()
    let event = CalendarMatchingTestFixtures.event(id: "event")

    #expect(CalendarMatchingTestFixtures.match(visits: [], events: [event]).isEmpty)
    #expect(CalendarMatchingTestFixtures.match(visits: [visit], events: []).isEmpty)
  }
}
