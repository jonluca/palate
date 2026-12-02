import SwiftUI

struct PhotoVisitAnalysisButton: View {
  let visitID: String
  @State private var remaining: Int?
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan

  var body: some View {
    VStack(alignment: .leading) {
      Button {
        scan.analyze(store: store, visitID: visitID)
      } label: {
        Label(
          remaining == 0 ? "No photos awaiting analysis" : "Scan Photos for Food",
          systemImage: "viewfinder")
      }.disabled(scan.isWorking || remaining == 0)
      if scan.visionVisitID == visitID {
        if scan.activity == .vision {
          ProgressView(value: scan.fraction) { Text(scan.detail).font(.caption) }
        } else if let message = scan.message {
          Text(message).font(.footnote)
        }
        if let failure = scan.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
      }
    }
    .task(id: store.revision) {
      remaining = try? await PhotoFoodAnalyzer.pendingCount(store.database, scope: .visit(visitID))
    }
  }
}
