import SwiftUI

struct PhotoVisitAnalysisButton: View {
  let visitID: String
  let canScan: Bool
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan

  var body: some View {
    VStack(alignment: .leading) {
      Button {
        scan.analyze(store: store, visitID: visitID)
      } label: {
        Label(
          canScan ? "Scan Photos for Food" : "No photos awaiting analysis",
          systemImage: "viewfinder")
      }.disabled(scan.isWorking || !canScan)
      if scan.visionVisitID == visitID {
        if scan.activity == .vision {
          ProgressView(value: scan.fraction) { Text(scan.detail).font(.caption) }
        } else if let message = scan.message {
          Text(message).font(.footnote)
        }
        if let failure = scan.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
      }
    }
  }
}
