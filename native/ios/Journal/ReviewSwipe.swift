import SwiftUI

struct ReviewSwipe: ViewModifier {
  let state: ReviewSwipeState
  let motion: ReviewMotion
  let enabled: Bool
  let choiceID: String?
  let commit: (Bool) -> Void
  @Environment(\.isEnabled) private var isEnabled
  @GestureState private var touching = false
  @State private var width: CGFloat = 0
  @State private var ready = false

  func body(content: Content) -> some View {
    content.offset(x: state.offset)
      .background {
        if state.offset != 0 {
          let confirm = state.offset > 0
          let color = confirm ? Color.green : Color.red
          Label(confirm ? "Confirm" : "Skip", systemImage: confirm ? "checkmark" : "xmark")
            .font(.subheadline.bold()).foregroundStyle(ready ? .white : color)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(ready ? color : .clear, in: .capsule)
            .padding(.horizontal, 12)
            .frame(
              maxWidth: .infinity, maxHeight: .infinity, alignment: confirm ? .leading : .trailing
            )
            .background(color.opacity(ready ? 0.16 : 0.08))
            .accessibilityHidden(true)
        }
      }
      .clipShape(.rect(cornerRadius: 16))
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      .contentShape(.rect)
      .simultaneousGesture(
        // Let the List's vertical pan recognize first when the touch starts scrolling.
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
          .updating($touching) { _, active, _ in active = true }
          .onChanged { value in
            guard isEnabled, enabled, !state.isLeaving else { return }
            if state.track == nil {
              state.track = ReviewSwipeTrack(start: value.translation, choiceID: choiceID)
            }
            guard let track = state.track, track != .inactive else { return }
            state.offset = track.offset(for: value.translation, width: width)
            ready =
              track.decision(
                at: value.translation, velocity: 0, width: width, choiceID: choiceID) != nil
          }
          .onEnded { value in
            guard isEnabled, enabled,
              let confirm = state.track?.decision(
                at: value.translation, velocity: value.velocity.width, width: width,
                choiceID: choiceID)
            else { return }
            ready = true
            state.prepareExit(to: confirm ? width : -width, motion: motion)
            commit(confirm)
          }
      )
      .onChange(of: touching) { _, active in
        // Buttons can fire on the same lift after onEnded. Keep the tap guard until
        // SwiftUI resets the gesture, which also handles system cancellation.
        if !active { cancelDrag() }
      }
      .onDisappear { cancelDrag() }
  }

  private func cancelDrag() {
    guard state.track != nil else { return }
    state.track = nil
    if state.offset != 0 {
      withAnimation(motion.settle) { state.offset = 0 }
    }
  }
}
