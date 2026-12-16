import SwiftUI

@MainActor @Observable
final class ReviewSwipeState {
  // Only the modifier reads the offset. Changing it must not rebuild the photo strip.
  var offset: CGFloat = 0
  @ObservationIgnored var track: ReviewSwipeTrack?
  @ObservationIgnored private var destination: CGFloat?
  @ObservationIgnored private var motion = ReviewMotion(fast: false, reduceMotion: false)

  var isLeaving: Bool { destination != nil }
  var blocksTap: Bool { isLeaving || track != nil }
  var removal: Animation? { motion.settle }

  func prepareExit(to target: CGFloat, motion: ReviewMotion) {
    track = nil
    destination = target
    self.motion = motion
  }

  func finishExit() async {
    guard let destination, let animation = motion.exit else { return }
    await withCheckedContinuation { continuation in
      withAnimation(animation) {
        offset = destination
      } completion: {
        continuation.resume()
      }
    }
  }

  func restore() {
    destination = nil
    withAnimation(motion.settle) { offset = 0 }
  }
}
