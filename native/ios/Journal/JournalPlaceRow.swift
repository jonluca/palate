import SwiftUI

/// Nearby suggestions contain the place only. Saved history appears on the home card.
struct JournalPlaceRow: View {
  let place: JournalPlace

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Text(place.name).font(.headline)
        if !place.award.isEmpty {
          let stars = JournalPlace.stars(place.award)
          Text(stars > 0 ? String(repeating: "★", count: stars) : place.award)
            .font(.subheadline.weight(.semibold)).foregroundStyle(.orange).accessibilityLabel(place.award)
        }
      }
      let details = [place.cuisine, place.location].filter { !$0.isEmpty }.joined(separator: " · ")
      if !details.isEmpty { Text(details).font(.subheadline).foregroundStyle(.secondary) }
    }.padding(.vertical, 5)
  }
}
