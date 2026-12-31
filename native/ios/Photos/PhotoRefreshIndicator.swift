import SwiftUI

struct PhotoRefreshIndicator: View {
  @Environment(PhotoScanCoordinator.self) private var scan

  var body: some View {
    if scan.activity == .automatic {
      let progress = scan.progress
      let percent = progress.fraction?.formatted(.percent.precision(.fractionLength(0)))
      let spoken = (percent.map { $0 + " · " } ?? "") + progress.detail
      VStack(spacing: 8) {
        HStack(spacing: 12) {
          if percent == nil {
            ProgressView().tint(PalateStyle.blue).frame(width: 32, height: 32)
              .accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 2) {
            Text("Updating photos").font(.footnote.weight(.semibold))
            Text(progress.detail).font(.caption).foregroundStyle(PalateStyle.secondaryText).lineLimit(2)
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Updating photos")
          .accessibilityValue(Text(verbatim: spoken))
          Spacer()
          if let percent {
            Text(percent).font(.caption.weight(.semibold)).monospacedDigit()
              .foregroundStyle(PalateStyle.blue).accessibilityHidden(true)
          }
          Button("Pause", action: scan.cancel).font(.footnote)
            .accessibilityLabel("Pause photo update")
        }
        if let fraction = progress.fraction {
          ProgressView(value: fraction).tint(PalateStyle.blue).accessibilityHidden(true)
        }
      }.padding(12).background(PalateStyle.blue.opacity(0.09), in: .rect(cornerRadius: 16))
        .overlay {
          RoundedRectangle(cornerRadius: 16).strokeBorder(PalateStyle.blue.opacity(0.22))
        }
    } else if scan.refreshInterrupted {
      HStack(spacing: 12) {
        Text("Photos stopped responding. Saved progress is safe.").font(.footnote)
        Spacer()
        Button("Retry", action: scan.retryRefresh)
        Button("Dismiss", systemImage: "xmark", action: scan.dismissRefreshError)
          .labelStyle(.iconOnly)
      }.padding(12).background(PalateStyle.surface, in: .rect(cornerRadius: 16))
    }
  }
}
