import SwiftUI

struct JournalHomeCard: View {
  let place: JournalPlace
  var visible: ((CGSize) -> Void)? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      JournalPhotoStrip(ids: place.preview, height: 128, cornerRadius: 0, visible: visible)
      if !place.preview.isEmpty { Divider() }
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline) {
            Text(place.name).font(.headline)
            if !place.award.isEmpty {
              let stars = JournalPlace.stars(place.award)
              Text(stars > 0 ? String(repeating: "★", count: stars) : place.award)
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange).accessibilityLabel(
                  place.award)
            }
          }
          if let last = place.lastVisit {
            Text("Last visit: \(last.formatted(date:.abbreviated,time:.omitted))").font(.footnote)
              .foregroundStyle(.secondary)
            if !place.previousAward.isEmpty {
              Text("Visited at \(place.previousAward)").font(.caption).foregroundStyle(.secondary)
            }
          } else {
            Text([place.cuisine, place.location].filter { !$0.isEmpty }.joined(separator: " · "))
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 2)
        VStack(alignment: .trailing, spacing: 6) {
          if place.visitCount > 1 {
            Text("\(place.visitCount.formatted()) visits").font(.caption.weight(.semibold)).padding(
              .horizontal, 8
            ).padding(.vertical, 3).background(.quaternary, in: .capsule)
          }
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            .frame(width: 27, height: 27).background(.quaternary, in: .circle)
        }
      }.padding(14)
    }.frame(maxWidth: .infinity, alignment: .leading).background(
      Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16)
    ).clipShape(.rect(cornerRadius: 16))
  }
}
