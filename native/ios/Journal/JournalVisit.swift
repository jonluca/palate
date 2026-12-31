import Foundation

struct JournalVisit: Identifiable, Sendable {
  let id: String
  enum Status: String, Decodable, Sendable { case pending, confirmed, rejected }
  let status: Status
  let restaurantID: String?
  let suggestedID: String?
  let name: String?
  let suggestion: String?
  let originalAward: String?
  let startMilliseconds: Double
  let start: Date
  let end: Date
  let timeZone: TimeZone?
  let latitude: Double
  let longitude: Double
  let photoCount: Int
  let food: Bool
  let event, eventTitle: String?
  let location: String?
  let allDay: Bool
  let notes: String
  let preview: [String]

  init(_ row: SQLRow) {
    id = row.string("id") ?? ""
    status = row.string("status").flatMap(Status.init) ?? .pending
    restaurantID = row.string("restaurantId")
    suggestedID = row.string("suggestedRestaurantId")
    name = row.string("restaurantName")
    suggestion = row.string("suggestedName")
    originalAward = row.string("awardAtVisit")
    startMilliseconds = row.double("startTime") ?? 0
    start = Date(timeIntervalSince1970: startMilliseconds / 1000)
    end = Date(timeIntervalSince1970: (row.double("endTime") ?? 0) / 1000)
    latitude = row.double("centerLat") ?? 0
    longitude = row.double("centerLon") ?? 0
    timeZone = JournalTimeZone.find(latitude: latitude, longitude: longitude)
    photoCount = row.int("photoCount") ?? 0
    food = row.int("foodProbable") == 1
    event = row.string("calendarEventTitle")
    eventTitle = event.map(CalendarTitleCleaner.cleanEventTitle)
    location = row.string("calendarEventLocation")
    allDay = row.int("calendarEventIsAllDay") == 1
    notes = row.string("notes") ?? ""
    preview = Self.photoIDs(row)
  }

  static func photoIDs(_ row: SQLRow) -> [String] {
    guard let value = row.string("preview") else { return [] }
    return (try? JSONDecoder().decode([String].self, from: Data(value.utf8))) ?? []
  }

  var title: String { name ?? suggestion ?? event ?? "Restaurant visit" }
  var albumName: String {
    name ?? suggestion ?? eventTitle ?? "Visit "
      + start.formatted(date: .numeric, time: .omitted)
  }
}
