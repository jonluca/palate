import SwiftUI

@MainActor @Observable
final class ReviewSwipeState {
  // Only the modifier reads the offset. Dragging must not rebuild the photo strip.
  enum Phase {
    case idle
    case dragging(ReviewSwipeTrack)
    case leaving(target: CGFloat, motion: ReviewMotion)
  }
  var offset: CGFloat = 0
  @ObservationIgnored var phase = Phase.idle

  var isLeaving: Bool { if case .leaving = phase { true } else { false } }
  var blocksTap: Bool { if case .idle = phase { false } else { true } }

  func finishExit() async -> Animation? {
    guard case let .leaving(target, motion) = phase, let animation = motion.exit else { return nil }
    await withCheckedContinuation { continuation in
      withAnimation(animation) { offset = target } completion: { continuation.resume() }
    }
    return motion.settle
  }

  func restore() {
    guard case let .leaving(_, motion) = phase else { return }
    phase = .idle
    withAnimation(motion.settle) { offset = 0 }
  }
}
