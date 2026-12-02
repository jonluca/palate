import SwiftUI

struct JournalPlaceRow: View {
  let place: JournalPlace
  var visible: ((CGSize) -> Void)? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      JournalPhotoStrip(ids: place.preview, height: 128, visible: visible)
      HStack(alignment: .firstTextBaseline) {
        Text(place.name).font(.headline)
        if !place.award.isEmpty {
          let n = JournalPlace.stars(place.award)
          Text(n > 0 ? String(repeating: "★", count: n) : place.award).font(
            .subheadline.weight(.semibold)
          ).foregroundStyle(.orange).accessibilityLabel(place.award)
        }
        Spacer(minLength: 0)
        if place.visitCount > 1 {
          Text("\(place.visitCount) visits").font(.caption.weight(.medium)).padding(.horizontal, 8)
            .padding(.vertical, 4).background(.quaternary, in: .capsule)
        }
      }
      if let date = place.lastVisit {
        HStack {
          Text("Last visit \(date.formatted(date:.abbreviated,time:.omitted))")
          if !place.previousAward.isEmpty { Text("· Visited at \(place.previousAward)") }
        }.font(.footnote).foregroundStyle(.secondary)
      } else if !place.cuisine.isEmpty || !place.location.isEmpty {
        Text([place.cuisine, place.location].filter { !$0.isEmpty }.joined(separator: " · ")).font(
          .subheadline
        ).foregroundStyle(.secondary)
      }
    }.padding(.vertical, 5)
  }
}
