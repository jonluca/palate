import SwiftUI

struct JournalHomeCard: View {
  let place: JournalPlace
  enum Kind { case guide, saved((CGSize) -> Void) }
  let kind: Kind
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if case .saved(let visible) = kind, !place.preview.isEmpty {
        JournalPhotoStrip(
          ids: place.preview, height: 128, cornerRadius: 0, spacing: 0, visible: visible)
        Rectangle().fill(PalateStyle.border).frame(height: 1)
      }
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Text(place.name).font(.headline).lineLimit(1)
            if let award = JournalPlace.awardBadge(place.award) {
              Text(award).font(.subheadline).accessibilityLabel(place.award)
            }
          }
          if case .guide = kind {
            if !place.cuisine.isEmpty { Text(place.cuisine).font(.footnote).foregroundStyle(PalateStyle.muted) }
            if !place.location.isEmpty { Text(place.location).font(.footnote).lineLimit(1).foregroundStyle(PalateStyle.muted) }
          } else if let last = place.lastVisitLabel {
            let previous = place.visitedAwardBadge.map { " · Visited at " + $0 } ?? ""
            Text("Last visit: \(last)\(previous)")
              .font(.footnote).foregroundStyle(PalateStyle.muted)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if case .guide = kind {
          HStack(spacing: 8) {
            Text(place.visitCount > 0 ? "Visited" : "Not visited").font(.caption)
              .foregroundStyle(place.visitCount > 0 ? PalateStyle.blue : PalateStyle.muted)
            arrow
          }
        } else {
          VStack(alignment: .trailing, spacing: 8) {
            if place.visitCount > 1 {
              Text(JournalStats.visitCount(place.visitCount)).font(.caption.weight(.semibold))
                .monospacedDigit().padding(.horizontal, 8).padding(.vertical, 4)
                .background(PalateStyle.surface.opacity(0.8), in: .capsule)
            }
            arrow
          }
        }
      }.padding(16)
    }.palateCard().contentShape(.rect)
  }

  private var arrow: some View {
    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
      .foregroundStyle(PalateStyle.muted).frame(width: 28, height: 28)
      .background(PalateStyle.surface.opacity(0.7), in: .circle)
  }
}
