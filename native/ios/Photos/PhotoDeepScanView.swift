import SwiftUI

struct PhotoDeepScanView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @State private var confirm = false
  @State private var started = false

  private var running: Bool { started && scan.activity == .vision && scan.visionVisitID == nil }

  var body: some View {
    Group {
      if (scan.pendingCount ?? 0) > 0 || running {
        SettingsUI.Card {
          SettingsUI.Row(
            title: "Deep Scan Photos", detail: "Thoroughly check remaining photos for missed food",
            symbol: "eye.fill", color: .pink)
          if running {
            ProgressView(value: scan.fraction).tint(.pink)
              .accessibilityLabel("Deep scan progress")
            Text(scan.detail.isEmpty ? "Preparing photos…" : scan.detail).font(.footnote)
            if let pace = scan.pace { Text(pace).font(.caption).foregroundStyle(.secondary) }
          } else {
            SettingsUI.Action(title: "Deep Scan All Photos", symbol: "eye.fill", color: .pink) {
              confirm = true
            }
            .disabled(scan.isWorking || (scan.pendingCount ?? 0) == 0)

          }
        }
      }
      if started, scan.activity == .idle, let result = scan.failure ?? scan.message {
        Text(result).font(.footnote).foregroundStyle(.secondary)
          .task(id: result) {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { started = false }
          }
      }
    }
    .alert("Deep Scan Photos", isPresented: $confirm) {
      Button("Cancel", role: .cancel) {}
      Button("Start Deep Scan") {
        started = true
        scan.analyze(store: store)
      }
    } message: {
      Text(
        "This will thoroughly check every remaining photo for food. It may take a while, but it can find photos the quick scan missed."
      )
    }
  }
}
