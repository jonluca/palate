import SwiftUI

struct PhotoVisitAnalysisButton: View {
  let visitID: String
  let canScan: Bool
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan

  var body: some View {
    VStack(alignment: .leading) {
      Button {
        scan.start(.visit(visitID), store: store)
      } label: {
        Label(
          canScan ? "Scan Photos for Food" : "No photos awaiting analysis",
          systemImage: "viewfinder")
      }.disabled(scan.isWorking || !canScan)
      if scan.lastScan == .visit(visitID) {
        if scan.activity != nil {
          ProgressView(value: scan.progress.fraction) { Text(scan.progress.detail).font(.caption) }
        } else if case .message(let message) = scan.notice {
          Text(message).font(.footnote)
        }
        if case .failure(let failure) = scan.notice { Text(failure).font(.footnote).foregroundStyle(.red) }
      }
    }
  }
}
