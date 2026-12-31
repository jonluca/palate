import Foundation

enum JournalSwipeTests {
  static func run(_ first: JournalPlace, _ second: JournalPlace) {
    func drag(_ x: CGFloat, _ y: CGFloat = 0) -> CGSize { CGSize(width: x, height: y) }
    let skip = ReviewSwipeTrack(start: drag(-12, 3), choiceID: nil)
    let confirm = ReviewSwipeTrack(start: drag(12, 3), choiceID: first.id)
    func decision(
      _ track: ReviewSwipeTrack, _ x: CGFloat, _ y: CGFloat = 0,
      speed: CGFloat = 0, width: CGFloat = 370, choice: JournalPlace? = first
    ) -> JournalVisit.Status? {
      let result = track.decision(at: drag(x, y), velocity: speed, width: width, choice: choice)
      if case .confirm(let place) = result { precondition(place.id == first.id) }
      return result?.status
    }

    // A short flick past the old threshold is safe, regardless of its speed.
    precondition(decision(skip, -114, speed: -2400) == nil)
    precondition(decision(confirm, 114, speed: 2400) == nil)
    precondition(decision(skip, -155) == nil)
    precondition(decision(confirm, 155) == nil)
    precondition(decision(skip, -156, 12, choice: nil) == .rejected)
    precondition(decision(confirm, 156, -12) == .confirmed)
    precondition(decision(confirm, 156, width: 410) == nil)
    precondition(decision(skip, -220, width: 0) == nil)

    // A vertical or ambiguous start can't turn into a swipe. Reversing direction
    // or pulling back while the card is still displaced also cancels a decision.
    for start in [drag(1, 11), drag(-9, 9), drag(11, -8)] {
      let scroll = ReviewSwipeTrack(start: start, choiceID: first.id)
      precondition(scroll.offset(for: drag(220, 25), width: 370) == 0)
      precondition(decision(scroll, -220) == nil && decision(scroll, 220) == nil)
    }
    precondition(decision(confirm, 220, -180) == nil)
    precondition(decision(skip, 220) == nil && decision(confirm, -220) == nil)
    precondition(decision(skip, -210, speed: 500) == nil)
    precondition(decision(confirm, 210, speed: -500) == nil)
    precondition(skip.offset(for: drag(-50), width: 370) == -42)
    precondition(confirm.offset(for: drag(50), width: 370) == 42)

    let missing = ReviewSwipeTrack(start: drag(14), choiceID: nil)
    precondition(missing.offset(for: drag(220), width: 370) == 0)
    precondition(decision(missing, 220) == nil)
    precondition(decision(confirm, 220, choice: nil) == nil)
    precondition(decision(confirm, 220, choice: second) == nil)
    print("Review swipe direction, distance, reversal and restaurant selection checks passed")
  }
}
