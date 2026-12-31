import CoreLocation
import SwiftUI

struct JournalReviewCard: View {
  enum Detail: Hashable {
    case visit(String, asset: String? = nil)
    case restaurant(String)
  }
  let row: JournalReviewRow
  private var visit: JournalVisit { row.visit }
  private var exact: JournalPlace? { row.exact }
  let searchMaps: Bool
  let loadingAction: JournalVisit.Status?
  let motion: ReviewMotion
  let visible: (CGSize) -> Void
  let open: (Detail) -> Void
  let find: () -> Void
  let apply: (JournalReviewRow.Decision, ReviewSwipeState?) -> Void
  @State private var nearby: (row: JournalReviewRow, options: JournalNearby.Options)?
  @State private var selectedID: String?
  @State private var expanded = false
  @State private var swipe = ReviewSwipeState()

  var body: some View {
    let request = searchMaps && exact == nil ? ObjectIdentifier(row) : nil
    let options = nearby.flatMap { $0.row === row && request != nil ? $0.options : nil } ?? row.options
    let choice = row.choice(in: options, selectedID: selectedID)
    VStack(alignment: .leading, spacing: 0) {
      JournalPhotoStrip(
        ids: visit.preview, height: 160, cornerRadius: 0, spacing: 0,
        openPhoto: { showVisit(asset: $0) }, visible: visible)
      VStack(alignment: .leading, spacing: 12) {
        Button { showVisit() } label: {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(JournalVisitRow.day(visit.start, in: visit.timeZone)).font(.subheadline.weight(.medium))
                let time = visit.allDay ? "All day" : JournalVisitRow.time(visit.start, in: visit.timeZone)
                Text("\(time) • \(visit.photoCount.formatted()) photos")
                  .font(.footnote).foregroundStyle(PalateStyle.muted)
              }
              Spacer(minLength: 5)
              if visit.food { badge("🍽️ Food Detected", color: .orange) }
              Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PalateStyle.muted)
            }
            let event = visit.eventTitle ?? ""
            if !event.isEmpty || exact != nil {
              HStack(spacing: 8) {
                if !event.isEmpty { badge(event, symbol: "calendar", color: PalateStyle.blue) }
                if exact != nil {
                  badge("Exact Match", symbol: "checkmark.seal.fill", color: .green).fixedSize()
                }
              }
            }
            if let exact { exactMatch(row.guide.first { $0.id == exact.id } ?? exact) }
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityHint("Open visit details")
        if exact == nil, let choice {
          // Keep vertical drags on the journal. The selected place must stay
          // visible even when its distance puts it below the first two results.
          let places = options.places
          choices(visiblePlaces(places, choice: choice), current: choice)
          if places.count > 2 {
            Button {
              guard !swipe.blocksTap else { return }
              expanded.toggle()
            } label: {
              Label(
                expanded ? "Show fewer restaurants" : "Show \(places.count - 2) more",
                systemImage: expanded ? "chevron.up" : "chevron.down"
              ).font(.footnote.weight(.medium)).frame(maxWidth: .infinity, minHeight: 32)
                .foregroundStyle(PalateStyle.blue).contentShape(.rect)
            }.buttonStyle(.plain)
          }
        }
        HStack(spacing: 8) {
          action("Skip", symbol: "xmark", color: .red, loading: loadingAction == .rejected) { decide(.skip) }
          Spacer(minLength: 0)
          if let choice {
            Button {
              guard !swipe.blocksTap else { return }
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              find()
            } label: {
              Text("Search").font(.footnote).underline().foregroundStyle(PalateStyle.muted)
                .padding(.vertical, 8)
            }.buttonStyle(.plain)
            action("Confirm", symbol: "checkmark", color: .green, loading: loadingAction == .confirmed) {
              decide(.confirm(choice))
            }
          } else {
            action("Find Restaurant", symbol: "magnifyingglass", color: .orange, loading: false) {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              find()
            }
          }
        }.disabled(loadingAction != nil)
      }.padding(16)
    }.palateCard()
      .modifier(ReviewSwipe(state: swipe, motion: motion, enabled: loadingAction == nil, choice: choice) {
        decide($0, swipe: swipe)
      })
      .onChange(of: ObjectIdentifier(row), initial: true) {
        // A quick Undo can reuse the departing cell for a fresh copy of the same visit.
        if loadingAction == nil && swipe.isLeaving { swipe = ReviewSwipeState() }
      }
      .onChange(of: visit.restaurantID) { selectedID = nil }
      .task(id: request) {
        guard request != nil,
          let places = try? await JournalNearby.shared.places(
            latitude: visit.latitude, longitude: visit.longitude),
          !Task.isCancelled, !places.isEmpty
        else { return }
        let options = await row.includingNearby(places)
        guard !Task.isCancelled else { return }
        nearby = (row, options)
      }
  }

  private func showVisit(asset: String? = nil) {
    guard !swipe.blocksTap else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    open(.visit(visit.id, asset: asset))
  }

  private func decide(_ decision: JournalReviewRow.Decision, swipe: ReviewSwipeState? = nil) {
    UINotificationFeedbackGenerator().notificationOccurred(decision.status == .confirmed ? .success : .warning)
    apply(decision, swipe)
  }

  private func badge(_ text: String, symbol: String? = nil, color: Color) -> some View {
    HStack(spacing: 4) {
      if let symbol { Image(systemName: symbol) }
      Text(text).lineLimit(1)
    }.font(.caption2.weight(.medium)).foregroundStyle(color)
      .padding(.horizontal, 8).padding(.vertical, 3).background(color.opacity(0.13), in: .capsule)
  }

  private func exactMatch(_ place: JournalPlace) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
          .frame(width: 24, height: 24).background(.green.opacity(0.18), in: .circle)
        Text("Calendar Match Found").foregroundStyle(PalateStyle.secondaryText)
      }.font(.footnote)
      Text(place.name).font(.headline).lineLimit(1)
      award(place.award, exact: true)
      if !place.cuisine.isEmpty {
        Text(place.cuisine).font(.footnote).foregroundStyle(PalateStyle.muted).lineLimit(1)
      }
    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
      .green.opacity(0.11), in: .rect(cornerRadius: 12))
  }

  private func visiblePlaces(_ places: [JournalPlace], choice: JournalPlace) -> [JournalPlace] {
    guard !expanded, places.count > 2 else { return places }
    let first = places[0]
    return [first, first.id == choice.id ? places[1] : choice]
  }

  private func choices(_ places: [JournalPlace], current: JournalPlace) -> some View {
    VStack(spacing: 4) {
      ForEach(places) { place in
        let selected = current.id == place.id
        let maps = place.id.hasPrefix("mapkit-")
        Button {
          guard !swipe.blocksTap else { return }
          UISelectionFeedbackGenerator().selectionChanged()
          if selected && !maps { open(.restaurant(place.id)) } else { selectedID = place.id }
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
              if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
              Text(place.name).font(.subheadline.weight(.medium)).lineLimit(1)
              Spacer(minLength: 0)
              if maps {
                Image(systemName: "map.fill").font(.caption2).foregroundStyle(PalateStyle.blue)
              }
              Text(distance(place)).font(.caption2).foregroundStyle(PalateStyle.muted)
            }
            award(place.award, exact: false)
            if maps && place.award.isEmpty {
              Text("Apple Maps").font(.caption2).foregroundStyle(PalateStyle.blue)
            }
            if !place.cuisine.isEmpty {
              Text(place.cuisine).font(.caption2).foregroundStyle(PalateStyle.muted)
            }
          }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(
              selected ? Color.green.opacity(0.10) : maps ? Color.blue.opacity(0.05) : .clear,
              in: .rect(cornerRadius: 12)
            )
            .overlay {
              if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(.green.opacity(0.4)) }
            }
            .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
      }
    }.fixedSize(horizontal: false, vertical: true)
  }

  private func award(_ value: String, exact: Bool) -> some View {
    let stars = JournalPlace.stars(value)
    return Group {
      if stars > 0 {
        let title = JournalStats.countLabel(stars, "Michelin Star", "Michelin Stars")
        Text("\(String(repeating: "⭐", count: stars))  \(title)")
      } else if value.localizedCaseInsensitiveContains("bib") {
        Text(exact ? "🍽️  Bib Gourmand" : "🍴  Bib Gourmand")
      } else if value.localizedCaseInsensitiveContains("selected")
        || (!exact && value.localizedCaseInsensitiveContains("guide"))
      {
        Text(exact ? "🏆  Michelin Selected" : "🔴  Michelin Selected")
      }
    }.font(.caption2).foregroundStyle(PalateStyle.secondaryText)
  }

  private func distance(_ place: JournalPlace) -> String {
    let meters =
      place.suggestedDistance
      ?? place.mapLocation.distance(
        from: CLLocation(latitude: visit.latitude, longitude: visit.longitude))
    return meters < 1000 ? "\(Int(meters.rounded()))m" : String(format: "%.1fkm", meters / 1000)
  }

  private func action(
    _ title: String, symbol: String, color: Color, loading: Bool, perform: @escaping () -> Void
  ) -> some View {
    Button(action: { if !swipe.blocksTap { perform() } }) {
      Group {
        if loading && !swipe.isLeaving {
          ProgressView().controlSize(.small)
        } else {
          Label(title, systemImage: symbol)
        }
      }
      .font(.subheadline.weight(.medium)).foregroundStyle(color)
      .padding(.horizontal, 14).padding(.vertical, 8)
      .background(color.opacity(color == .red ? 0.10 : 0.18), in: .capsule)
    }.buttonStyle(.plain)
  }
}
