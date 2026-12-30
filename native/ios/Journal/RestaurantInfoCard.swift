import MapKit
import SwiftUI

extension JournalPlace {
  var websiteURL: URL? {
    let value = website.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: value.contains("://") ? value : "https://" + value),
      url.host?.isEmpty == false, ["https", "http"].contains(url.scheme?.lowercased())
    else { return nil }
    return url
  }
  var phoneURL: URL? {
    let number = phone.filter { $0.isNumber || $0 == "+" }
    return number.contains(where: \.isNumber) ? URL(string: "tel:" + number) : nil
  }
  func openInMaps() {
    let item: MKMapItem
    if #available(iOS 26, *) {
      item = MKMapItem(location: mapLocation, address: nil)
    } else {
      item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
    }
    item.name = name
    item.openInMaps()
  }
}

struct RestaurantInfoCard: View {
  let place: JournalPlace
  let edit: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text(place.name).font(.largeTitle.bold())
        let price = String(repeating: "$", count: max(0, min(place.price ?? 0, 5)))
        if !place.cuisine.isEmpty || !price.isEmpty {
          Text([place.cuisine, price].filter { !$0.isEmpty }.joined(separator: "   ·  ")).font(.subheadline)
            .foregroundStyle(PalateStyle.secondaryText)
        }
      }
      if !place.address.isEmpty {
        Button(action: place.openInMaps) { row("Address", place.address, "location.fill", .blue) }
      }
      if let url = place.phoneURL {
        Link(destination: url) { row("Phone", place.phone, "phone.fill", .green) }
      }
      if let url = place.websiteURL {
        Link(destination: url) {
          row(
            "Website",
            place.website.replacingOccurrences(
              of: "^https?://", with: "", options: .regularExpression), "globe", .purple)
        }
      }
      if !place.notes.isEmpty {
        Divider()
        row("Notes", place.notes, "note.text", .orange)
      }
      if place.address.isEmpty && place.cuisine.isEmpty && (place.price ?? 0) == 0 && place.phone.isEmpty
        && place.website.isEmpty && place.notes.isEmpty
      {
        Button(action: edit) {
          VStack(spacing: 8) {
            Image(systemName: "plus.circle").font(.title2)
            Text("Add restaurant details").font(.footnote)
          }
          .foregroundStyle(PalateStyle.muted).frame(maxWidth: .infinity).padding(16).background(
            PalateStyle.surface.opacity(0.5), in: .rect(cornerRadius: 8))
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(16).palateCard()
  }
  private func row(_ label: String, _ value: String, _ icon: String, _ tint: Color) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon).font(.system(size: 14)).foregroundStyle(tint).frame(
        width: 32, height: 32
      ).background(tint.opacity(0.15), in: .circle)
      VStack(alignment: .leading, spacing: 2) {
        Text(label).font(.footnote).foregroundStyle(PalateStyle.muted)
        Text(value).font(.subheadline).foregroundStyle(
          label == "Notes" ? PalateStyle.secondaryText : tint)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
  }
}
