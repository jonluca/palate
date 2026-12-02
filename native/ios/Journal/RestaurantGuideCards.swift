import SwiftUI

struct RestaurantGuideCards: View {
  let guide: JournalGuideDetails
  private var facilities: [String] {
    guide.facilities.split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
  }
  var body: some View {
    if !guide.description.isEmpty || !guide.facilities.isEmpty || !guide.guideURL.isEmpty
      || guide.currentListing != nil
    {
      VStack(alignment: .leading, spacing: 16) {
        title("Michelin Guide", "book.fill")
        if let listing = guide.currentListing { block("Current listing") { Text(listing) } }
        if !guide.description.isEmpty {
          block("Inspector's Notes") {
            ViewThatFits(in: .vertical) {
              Text(guide.description).fixedSize(horizontal: false, vertical: true)
              ScrollView { Text(guide.description) }
            }
            .frame(maxHeight: 120).padding(8).foregroundStyle(PalateStyle.secondaryText).background(
              PalateStyle.surface.opacity(0.3), in: .rect(cornerRadius: 8))
          }
        }
        if !facilities.isEmpty {
          block("Facilities & Services") {
            PalateWrapLayout {
              ForEach(Array(facilities.enumerated()), id: \.offset) { _, facility in
                Text(facility).font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                  .background(PalateStyle.surface, in: .capsule)
              }
            }
          }
        }
        if let url = URL(string: guide.guideURL), url.scheme == "https" {
          Link(destination: url) {
            HStack {
              Label("View on Michelin Guide", systemImage: "link")
              Spacer()
              Image(systemName: "arrow.up.right")
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(.red).padding(12).background(
              .red.opacity(0.1), in: .rect(cornerRadius: 12))
          }
        }
      }.padding(16).palateCard().padding(.top, 8)
    }
    if !guide.awards.isEmpty {
      VStack(alignment: .leading, spacing: 14) {
        title(
          "Michelin Guide History", "star.circle.fill",
          caption:
            "\(guide.awards.count) \(guide.awards.count == 1 ? "year" : "years") of recognition")
        ForEach(guide.awards) { award in
          let first = award.id == guide.awards.first?.id
          let text = award.distinction.lowercased()
          HStack(spacing: 12) {
            VStack(spacing: 4) {
              Image(
                systemName: text.contains("star")
                  ? "star.fill" : text.contains("bib") ? "face.smiling.fill" : "checkmark.seal.fill"
              )
              .foregroundStyle(
                first
                  ? (text.contains("star") ? Color.yellow : text.contains("bib") ? .red : .blue)
                  : PalateStyle.muted
              )
              .frame(width: 32, height: 32).background(
                first ? Color.yellow.opacity(0.2) : PalateStyle.surface, in: .circle)
              if award.id != guide.awards.last?.id {
                Rectangle().fill(.white.opacity(0.1)).frame(width: 2, height: 16)
              }
            }
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(award.distinction)
                if award.green {
                  Text("🌿 Green").font(.caption2).foregroundStyle(.green).padding(3).background(
                    .green.opacity(0.2), in: .rect(cornerRadius: 4))
                }
              }
              if !award.price.isEmpty {
                Text(award.price).font(.caption).foregroundStyle(PalateStyle.muted)
              }
            }
            Spacer()
            Text(verbatim: String(award.year)).foregroundStyle(first ? .white : PalateStyle.muted)
          }.font(first ? .subheadline.weight(.semibold) : .footnote)
        }
      }.padding(16).palateCard().padding(.top, 8)
    }
  }
  private func block<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 5) {
      Text(label.uppercased()).font(.footnote).tracking(0.5).foregroundStyle(PalateStyle.muted)
      content()
    }
  }
  private func title(_ label: String, _ icon: String, caption: String? = nil) -> some View {
    HStack(spacing: 8) {
      Image(systemName: icon).foregroundStyle(.red).frame(width: 32, height: 32).background(
        .red.opacity(0.15), in: .circle)
      VStack(alignment: .leading) {
        Text(label).font(.headline)
        if let caption { Text(caption).font(.footnote).foregroundStyle(PalateStyle.muted) }
      }
    }
  }
}
