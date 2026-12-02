import SwiftUI

struct PhotoRefreshIndicator: View {
  @Environment(PhotoScanCoordinator.self) private var scan
  @State private var visible = false
  var body: some View {
    VStack(spacing: 0) {
      if scan.activity == .automatic && visible {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          VStack(alignment: .leading, spacing: 2) {
            Text("Updating photos").font(.caption.bold())
            Text(scan.detail).font(.caption2).foregroundStyle(.secondary)
          }
          Spacer()
          if let fraction = scan.fraction {
            Text(fraction, format: .percent.precision(.fractionLength(0))).font(
              .caption.monospacedDigit())
          }
        }
        .padding(.horizontal).padding(.vertical, 7).background(.regularMaterial)
        .accessibilityElement(children: .combine)
      }
    }.task(id: scan.activity) {
      visible = false
      guard scan.activity == .automatic else { return }
      do {
        try await Task.sleep(for: .milliseconds(350))
        visible = true
      } catch {}
    }
  }
}
