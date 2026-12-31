import SwiftUI

/// Direct manipulation still needs a short settling animation in Fast Animations mode.
struct ReviewMotion {
  let fast: Bool
  let reduceMotion: Bool

  var scroll: Animation? { fast || reduceMotion ? nil : .default }
  var exit: Animation? { reduceMotion ? nil : .easeOut(duration: fast ? 0.11 : 0.18) }
  var settle: Animation? { reduceMotion ? nil : .easeOut(duration: fast ? 0.13 : 0.22) }
}
