import SwiftUI

struct PhotoRefreshIndicator: View {
  @Environment(PhotoScanCoordinator.self) private var scan
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = false

  var body: some View {
    Group {
      if scan.activity == .automatic && visible {
        VStack(spacing: 8) {
          HStack(spacing: 12) {
            Group {
              if reduceMotion {
                Image(systemName: "arrow.triangle.2.circlepath")
              } else {
                ProgressView().controlSize(.small).tint(PalateStyle.blue)
              }
            }.foregroundStyle(PalateStyle.blue).frame(width: 32, height: 32)
              .background(PalateStyle.blue.opacity(0.15), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
              Text("Updating photos").font(.footnote.weight(.semibold))
              Text(scan.detail).font(.caption).foregroundStyle(PalateStyle.secondaryText).lineLimit(
                2)
            }
            Spacer()
            if let fraction = scan.fraction {
              Text(fraction, format: .percent.precision(.fractionLength(0)))
                .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(
                  PalateStyle.blue)
            }
          }
          GeometryReader { geo in
            ZStack(alignment: .leading) {
              Capsule().fill(PalateStyle.blue.opacity(0.15))
              if let progress = scan.fraction {
                Capsule().fill(PalateStyle.blue).frame(
                  width: geo.size.width * min(1, max(0, progress)))
              }
            }
          }.frame(height: 6)
        }.padding(12).background(PalateStyle.blue.opacity(0.09), in: .rect(cornerRadius: 16))
          .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(PalateStyle.blue.opacity(0.22))
          }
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
