import SwiftUI

struct JournalVisitRow: View {
  let visit: JournalVisit
  var showsPreview = true
  var visible: ((CGSize) -> Void)? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if showsPreview { JournalPhotoStrip(ids: visit.preview, visible: visible) }
      Text(visit.title).font(.headline)
      Text(JournalTimeZone.date(visit)).font(.subheadline).foregroundStyle(.secondary)
      HStack {
        Label(
          visit.status.capitalized,
          systemImage: visit.status == "confirmed"
            ? "checkmark.circle.fill" : visit.status == "rejected" ? "minus.circle" : "clock")
        Spacer()
        if visit.food { Image(systemName: "fork.knife").accessibilityLabel("Food detected") }
        Label("\(visit.photoCount)", systemImage: "photo")
      }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
      if let event = visit.event, event != visit.title {
        Label(event, systemImage: "calendar").font(.footnote)
      }
    }.padding(.vertical, 5)
  }
}
