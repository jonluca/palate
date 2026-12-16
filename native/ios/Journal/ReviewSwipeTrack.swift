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
    if start.width < 0 {
      self = .skip
    } else if let choiceID {
      self = .confirm(choiceID)
    } else {
      self = .inactive
    }
  }

  static func threshold(width: CGFloat) -> CGFloat { width * 0.4 }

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

  func decision(at movement: CGSize, velocity: CGFloat, width: CGFloat, choiceID: String?) -> Bool?
  {
    let distance = offset(for: movement, width: width)
    // Velocity can cancel a pullback, but a short flick never makes a decision.
    guard width > 0, abs(distance) >= Self.threshold(width: width), Self.isHorizontal(movement)
    else { return nil }
    switch self {
    case .skip where velocity < 300: return false
    case .confirm(let original) where original == choiceID && velocity > -300: return true
    default: return nil
    }
  }
}
