import CalendarMatchingCore
import ProfilerCore

enum CalendarMatchChecksum {
  static func signature(_ matches: [CalendarVisitMatch]) -> String {
    var hash = FNV1a.offset
    func add(_ value: String) {
      hash = FNV1a.hash([0xff], startingAt: FNV1a.hash(value.utf8, startingAt: hash))
    }
    for match in matches {
      add(match.visitId)
      add(match.event.id)
      add(match.suggestedRestaurantId ?? "")
    }
    return "\(matches.count):\(FNV1a.hex(hash))"
  }
}
