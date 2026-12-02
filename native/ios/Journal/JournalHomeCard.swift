import SwiftUI

struct JournalHomeCard: View {
  let place: JournalPlace
  var guideResult = false
  var visible: ((CGSize) -> Void)? = nil

  private func badge(_ award: String) -> String? {
    let stars = JournalPlace.stars(award)
    if stars > 0 { return String(repeating: "⭐", count: stars) }
    if award.localizedCaseInsensitiveContains("bib gourmand") { return "🍽️ Bib" }
    if award.localizedCaseInsensitiveContains("green star") { return "🌿" }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !guideResult && !place.preview.isEmpty {
        JournalPhotoStrip(
          ids: place.preview, height: 128, cornerRadius: 0, spacing: 0, visible: visible)
        Rectangle().fill(PalateStyle.border).frame(height: 1)
      }
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: guideResult ? 4 : 2) {
          HStack(spacing: 8) {
            Text(place.name).font(.headline).lineLimit(1)
            if let award = badge(place.award) {
              Text(award).font(.subheadline).accessibilityLabel(place.award)
            }
          }
          if guideResult {
            if !place.cuisine.isEmpty {
              Text(place.cuisine).font(.footnote).foregroundStyle(PalateStyle.muted)
            }
            if !place.location.isEmpty {
              Text(place.location).font(.footnote).lineLimit(1).foregroundStyle(PalateStyle.muted)
            }
          } else if let last = place.lastVisit {
            let previous = badge(place.previousAward).map { " · Visited at " + $0 } ?? ""
            Text("Last visit: \(last.formatted(date: .abbreviated, time: .omitted))\(previous)")
              .font(.footnote).foregroundStyle(PalateStyle.muted)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if guideResult {
          HStack(spacing: 8) {
            Text(place.visitCount > 0 ? "Visited" : "Not visited").font(.caption)
              .foregroundStyle(place.visitCount > 0 ? PalateStyle.blue : PalateStyle.muted)
            arrow
          }
        } else {
          VStack(alignment: .trailing, spacing: 8) {
            if place.visitCount > 1 {
              HStack(spacing: 4) {
                Text(place.visitCount.formatted()).font(.caption.weight(.semibold))
                  .monospacedDigit()
                Text("visits").font(.caption2).foregroundStyle(PalateStyle.muted)
              }.padding(.horizontal, 8).padding(.vertical, 4).background(
                PalateStyle.surface.opacity(0.8), in: .capsule)
            }
            arrow
          }
        }
      }.padding(guideResult || place.preview.isEmpty ? 16 : 14)
    }.palateCard().contentShape(.rect)
  }

  private var arrow: some View {
    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
      .foregroundStyle(PalateStyle.muted).frame(width: 28, height: 28)
      .background(PalateStyle.surface.opacity(0.7), in: .circle)
  }
}
