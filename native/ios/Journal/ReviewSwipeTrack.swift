import Foundation

/// Lock one intent for the entire touch, even if the list moves or nearby results arrive.
enum ReviewSwipeTrack: Equatable {
  case inactive
  case skip
  case confirm(String)

  init(start: CGSize, choiceID: String?) {
    guard Self.isHorizontal(start) else {
      self = .inactive
      return
    }
    self = start.width < 0 ? .skip : choiceID.map(Self.confirm) ?? .inactive
  }

  private static func isHorizontal(_ movement: CGSize) -> Bool {
    abs(movement.width) > abs(movement.height) * 1.6
  }

  func offset(for movement: CGSize, width: CGFloat) -> CGFloat {
    // Start near zero when the recognizer engages, then track the finger one-to-one.
    switch self {
    case .inactive: 0
    case .skip: max(-width, min(0, movement.width + 8))
    case .confirm: min(width, max(0, movement.width - 8))
    }
  }

  func decision(
    at movement: CGSize, velocity: CGFloat, width: CGFloat, choice: JournalPlace?
  ) -> JournalReviewRow.Decision? {
    let distance = offset(for: movement, width: width)
    // Velocity can cancel a pullback, but a short flick never makes a decision.
    guard width > 0, abs(distance) >= width * 0.4, Self.isHorizontal(movement) else { return nil }
    switch self {
    case .skip where velocity < 300: return .skip
    case .confirm(let original) where velocity > -300:
      guard let choice, choice.id == original else { return nil }
      return .confirm(choice)
    default: return nil
    }
  }
}
