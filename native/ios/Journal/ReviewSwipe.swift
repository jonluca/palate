import SwiftUI

struct ReviewSwipe: ViewModifier {
  let state: ReviewSwipeState
  let motion: ReviewMotion
  let enabled: Bool
  let choice: JournalPlace?
  let commit: (JournalReviewRow.Decision) -> Void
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
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .contentShape(.rect)
      .simultaneousGesture(
        // Let the List's vertical pan recognize first when the touch starts scrolling.
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
          .updating($touching) { _, active, _ in active = true }
          .onChanged { value in
            guard isEnabled, enabled else { return }
            if case .idle = state.phase {
              state.phase = .dragging(ReviewSwipeTrack(start: value.translation, choiceID: choice?.id))
            }
            guard case .dragging(let track) = state.phase, track != .inactive else { return }
            state.offset = track.offset(for: value.translation, width: width)
            ready = track.decision(at: value.translation, velocity: 0, width: width, choice: choice) != nil
          }
          .onEnded { value in
            guard isEnabled, enabled, case .dragging(let track) = state.phase,
              let decision = track.decision(
                at: value.translation, velocity: value.velocity.width, width: width, choice: choice)
            else { return }
            ready = true
            state.phase = .leaving(target: decision.status == .confirmed ? width : -width, motion: motion)
            commit(decision)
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
    guard case .dragging = state.phase else { return }
    state.phase = .idle
    withAnimation(motion.settle) { state.offset = 0 }
  }
}
