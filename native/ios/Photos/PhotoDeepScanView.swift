import SwiftUI

struct PhotoDeepScanView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @State private var confirm = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Deep Scan Photos", systemImage: "eye.fill").font(.headline)
      Text("Check remaining photos for food using on-device image analysis.").font(.footnote)
        .foregroundStyle(
          .secondary)
      if scan.isWorking {
        ProgressView(value: scan.fraction)
        Text(scan.detail).font(.footnote)
      } else {
        if let count = scan.pendingCount {
          Text("\(count.formatted()) photos remaining").font(.subheadline)
        }
        Button("Start Deep Scan") { confirm = true }.disabled(scan.pendingCount == 0)
        if let message = scan.message { Text(message).font(.footnote) }
      }
      if let failure = scan.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
    }
    .padding(.vertical, 4)
    .task { await scan.updateCounts(store: store) }
    .confirmationDialog(
      "Check remaining photos for food?", isPresented: $confirm, titleVisibility: .visible
    ) {
      Button("Start Deep Scan") { scan.analyze(store: store) }
    }
  }
}
