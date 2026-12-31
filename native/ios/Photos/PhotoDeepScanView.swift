import SwiftUI

struct PhotoDeepScanView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @State private var confirm = false
  @State private var started = false

  private var running: Bool { started && scan.activity == .deep(completesScan: false) }

  var body: some View {
    Group {
      if (scan.pendingCount ?? 0) > 0 || running {
        SettingsUI.Card {
          SettingsUI.Row(
            title: "Deep Scan Photos", detail: "Thoroughly check remaining photos for missed food",
            symbol: "eye.fill", color: .pink)
          if running {
            ProgressView(value: scan.progress.fraction).tint(.pink)
              .accessibilityLabel("Deep scan progress")
            Text(scan.progress.detail).font(.footnote)
            if let pace = scan.progress.pace { Text(pace).font(.caption).foregroundStyle(.secondary) }
          } else {
            SettingsUI.Action(title: "Deep Scan All Photos", symbol: "eye.fill", color: .pink) {
              confirm = true
            }
            .disabled(scan.isWorking)
          }
        }
      }
      if started, !scan.isWorking, let result = scan.notice?.text {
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
        scan.start(.deep(completesScan: false), store: store)
      }
    } message: {
      Text(
        "This will thoroughly check every remaining photo for food. It may take a while, but it can find photos the quick scan missed."
      )
    }
  }
}
