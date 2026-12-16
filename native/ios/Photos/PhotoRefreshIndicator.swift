import SwiftUI

struct PhotoRefreshIndicator: View {
  @Environment(PhotoScanCoordinator.self) private var scan

  private var spokenProgress: String {
    guard let fraction = scan.fraction else { return scan.detail }
    let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
    return percent + " · " + scan.detail
  }

  var body: some View {
    Group {
      if scan.activity == .automatic {
        VStack(spacing: 8) {
          HStack(spacing: 12) {
            if scan.fraction == nil {
              ProgressView().tint(PalateStyle.blue).frame(width: 32, height: 32)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("Updating photos").font(.footnote.weight(.semibold))
              Text(scan.detail).font(.caption).foregroundStyle(PalateStyle.secondaryText).lineLimit(
                2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Updating photos")
            .accessibilityValue(Text(verbatim: spokenProgress))
            Spacer()
            if let fraction = scan.fraction {
              Text(fraction, format: .percent.precision(.fractionLength(0)))
                .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(
                  PalateStyle.blue
                )
                .accessibilityHidden(true)
            }
            Button("Pause", action: scan.cancel).font(.footnote)
              .accessibilityLabel("Pause photo update")
          }
          if let progress = scan.fraction {
            ProgressView(value: progress).tint(PalateStyle.blue).accessibilityHidden(true)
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
}
