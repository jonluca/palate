import CoreLocation
import SwiftUI

struct JournalReviewCard: View {
  let row: JournalReviewRow
  private var visit: JournalVisit { row.visit }
  private var exact: JournalPlace? { row.exact }
  let searchMaps: Bool
  let loadingAction: Bool?
  let visible: (CGSize) -> Void
  let openVisit: () -> Void
  let openPhoto: (String) -> Void
  let openRestaurant: (String) -> Void
  let find: () -> Void
  let apply: (Bool, JournalPlace?) -> Void
  @State private var nearby: (request: MapRequest, options: JournalNearby.Options)?
  @State private var selectedID: String?
  @State private var expanded = false
  @State private var swipe = ReviewSwipeState()

  var body: some View {
    let request = MapRequest(
      snapshot: ObjectIdentifier(row), enabled: searchMaps && exact == nil)
    let options = nearby.flatMap { $0.request == request ? $0.options : nil } ?? row.options
    let choice =
      exact ?? options.places.first { $0.id == selectedID } ?? options.recommended
      ?? options.places.first
    VStack(alignment: .leading, spacing: 0) {
      JournalPhotoStrip(
        ids: visit.preview, height: 160, cornerRadius: 0, spacing: 0,
        openPhoto: {
          if !swipe.blocksTap {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            openPhoto($0)
          }
        }, visible: visible)
      VStack(alignment: .leading, spacing: 12) {
        Button(action: {
          if !swipe.blocksTap {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            openVisit()
          }
        }) {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(formattedDate).font(.subheadline.weight(.medium))
                Text("\(formattedTime) • \(visit.photoCount.formatted()) photos")
                  .font(.footnote).foregroundStyle(PalateStyle.muted)
              }
              Spacer(minLength: 5)
              if visit.food { badge("🍽️ Food Detected", color: .orange) }
              Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(
                PalateStyle.muted)
            }
            let event = row.event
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
          action("Skip", symbol: "xmark", color: .red, loading: loadingAction == false) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            apply(false, nil)
          }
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
            action("Confirm", symbol: "checkmark", color: .green, loading: loadingAction == true) {
              UINotificationFeedbackGenerator().notificationOccurred(.success)
              apply(true, choice)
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
      .modifier(
        ReviewSwipe(state: swipe, enabled: loadingAction == nil, canConfirm: choice != nil) {
          confirm in
          UINotificationFeedbackGenerator().notificationOccurred(confirm ? .success : .warning)
          apply(confirm, confirm ? choice : nil)
        }
      )
      .task(id: request) {
        guard request.enabled,
          let places = try? await JournalNearby.shared.places(
            latitude: visit.latitude, longitude: visit.longitude),
          !Task.isCancelled, !places.isEmpty
        else { return }
        let options = await row.includingNearby(places)
        guard !Task.isCancelled else { return }
        nearby = (request, options)
      }
  }

  private struct MapRequest: Equatable {
    let snapshot: ObjectIdentifier
    let enabled: Bool
  }

  private var formattedDate: String {
    var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
    style.locale = JournalVisitRow.displayLocale
    style.timeZone = visit.timeZone ?? .current
    return visit.start.formatted(style)
  }
  private var formattedTime: String {
    var style = Date.FormatStyle(date: .omitted, time: .shortened)
    style.locale = JournalVisitRow.displayLocale
    style.timeZone = visit.timeZone ?? .current
    return visit.start.formatted(style)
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
          if selected && !maps { openRestaurant(place.id) } else { selectedID = place.id }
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

  @ViewBuilder private func award(_ value: String, exact: Bool) -> some View {
    let stars = JournalPlace.stars(value)
    if stars > 0 {
      Text(
        "\(String(repeating: "⭐", count: stars))  \(stars) Michelin Star\(stars == 1 ? "" : "s")"
      )
      .font(.caption2).foregroundStyle(PalateStyle.secondaryText)
    } else if value.localizedCaseInsensitiveContains("bib") {
      Text(exact ? "🍽️  Bib Gourmand" : "🍴  Bib Gourmand").font(.caption2).foregroundStyle(
        PalateStyle.secondaryText)
    } else if value.localizedCaseInsensitiveContains("selected")
      || (!exact && value.localizedCaseInsensitiveContains("guide"))
    {
      Text(exact ? "🏆  Michelin Selected" : "🔴  Michelin Selected").font(.caption2).foregroundStyle(
        PalateStyle.secondaryText)
    }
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
        if loading { ProgressView().controlSize(.small) } else { Label(title, systemImage: symbol) }
      }
      .font(.subheadline.weight(.medium)).foregroundStyle(color).padding(.horizontal, 14).padding(
        .vertical, 8
      )
      .background(color.opacity(color == .red ? 0.10 : 0.18), in: .capsule)
    }.buttonStyle(.plain)
  }
}

/// Review commits at a quarter of the screen width. Keep the drag state off the suggestion rows.
@MainActor private final class ReviewSwipeState {
  private var lastDrag: ContinuousClock.Instant?
  var blocksTap: Bool { lastDrag.map { $0.duration(to: .now) < .milliseconds(250) } ?? false }
  func dragged() { lastDrag = .now }
}
private struct ReviewSwipe: ViewModifier {
  let state: ReviewSwipeState
  let enabled: Bool
  let canConfirm: Bool
  let commit: (Bool) -> Void
  @GestureState private var drag: CGFloat = 0
  @State private var width: CGFloat = 0

  func body(content: Content) -> some View {
    content.offset(x: drag)
      .background {
        if drag != 0 {
          let confirm = drag > 0
          HStack {
            if !confirm { Spacer() }
            Label(confirm ? "Confirm" : "Skip", systemImage: confirm ? "checkmark" : "xmark")
              .font(.subheadline.bold()).foregroundStyle(.white)
            if confirm { Spacer() }
          }.padding(.horizontal, 20).frame(maxHeight: .infinity)
            .background(confirm ? Color.green : Color.red)
            .accessibilityHidden(true)
        }
      }.clipShape(.rect(cornerRadius: 16))
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      .contentShape(.rect)
      .simultaneousGesture(
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
          .updating($drag) { value, position, _ in
            let movement = value.translation
            guard enabled, abs(movement.width) > abs(movement.height) * 1.4 else { return }
            state.dragged()
            position = canConfirm ? movement.width : min(0, movement.width)
          }
          .onEnded { value in
            let movement = value.translation
            guard enabled, width > 0, abs(movement.width) > (width + 32) * 0.25,
              abs(movement.width) > abs(movement.height) * 1.4,
              movement.width < 0 || canConfirm
            else { return }
            state.dragged()
            commit(movement.width > 0)
          }
      )
  }
}
