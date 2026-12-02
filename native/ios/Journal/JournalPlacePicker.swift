import MapKit
import SwiftUI

struct JournalPlacePicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateStore.self) private var store
  let latitude: Double
  let longitude: Double
  var initialQuery = ""
  var calendarTitle: String?
  var suggested: [JournalPlace]?
  let select: (JournalPlace) -> Void
  @State private var query = ""
  @State private var visited: [JournalPlace] = []
  @State private var moreVisited = false
  @State private var guide: [JournalPlace] = []
  @State private var maps: [JournalPlace] = []
  @State private var error: String?
  @State private var searching = false
  @AppStorage("googleMapsApiKey") private var googleKey = ""
  @State private var google: [JournalGooglePlaces.Place] = []
  @State private var googleBusy = false
  private enum Source { case nearby, apple, google }
  @State private var source = Source.nearby

  var body: some View {
    NavigationStack {
      List {
        if let calendarTitle {
          Text("Calendar: \(CalendarTitleCleaner.cleanEventTitle(calendarTitle))").font(.footnote)
            .foregroundStyle(.secondary)
        }
        if source == .nearby {
          if !visited.isEmpty {
            Section("Your Restaurants") {
              ForEach(ranked(visited)) { place in row(place) }
              if moreVisited { Button("Show More") { Task { await nextVisitedPage() } } }
            }
          }
          if !guide.isEmpty || !searching {
            Section("Nearby Restaurants") {
              ForEach(ranked(guide)) { place in row(place) }
              if !searching && guide.isEmpty {
                Text("No restaurants found nearby").foregroundStyle(.secondary)
              }
            }
          }
        } else if source == .apple {
          Section {
            if searching { ProgressView("Searching Apple Maps...") }
            ForEach(ranked(maps)) { place in row(place) }
            if !searching && maps.isEmpty {
              Text("No restaurants found nearby").foregroundStyle(.secondary)
            }
          } header: {
            providerHeader("Apple Maps Results")
          }
        } else {
          Section {
            if googleBusy { ProgressView() }
            ForEach(ranked(preferGuide(google.map(JournalPlace.init(google:))))) { place in
              row(place)
            }
            if !googleBusy && google.isEmpty {
              Text("No restaurants found nearby").foregroundStyle(.secondary)
            }
          } header: {
            providerHeader("Google Maps Results")
          }
        }
        if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
      }
      .safeAreaInset(edge: .bottom) {
        if source == .nearby {
          if googleKey.isEmpty {
            Text("Set a Google Maps API key in Settings to search Google Maps").font(.footnote)
              .foregroundStyle(.secondary).padding().frame(maxWidth: .infinity).background(.bar)
          } else {
            Button(googleBusy ? "Searching..." : "Search Google Maps Instead") { googleSearch() }
              .buttonStyle(.bordered).disabled(googleBusy).padding().frame(maxWidth: .infinity)
              .background(.bar)
          }
        }
      }
      .navigationTitle("Select Restaurant").navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $query, placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search restaurants..."
      )
      .textInputAutocapitalization(.never).autocorrectionDisabled()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
        }
      }
      .onAppear { query = initialQuery }
      .task(id: query) { await search() }
    }
  }

  private func providerHeader(_ title: String) -> some View {
    HStack {
      Button("Back to nearby restaurants", systemImage: "chevron.left") { source = .nearby }
        .labelStyle(.iconOnly)
      Text(title)
      if !sortTerm.isEmpty { Text("(sorted by match)").font(.caption) }
    }
  }
  private var sortTerm: String {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return CalendarNameNormalizer.normalize(text.isEmpty ? calendarTitle ?? "" : text)
  }
  private func preferGuide(_ results: [JournalPlace]) -> [JournalPlace] {
    var preferred = [String: JournalPlace]()
    for place in (visited + guide) where place.id.hasPrefix("michelin-") {
      let name = CalendarNameNormalizer.normalize(place.name)
      if preferred[name] == nil
        || (place.suggestedDistance ?? .infinity)
          < (preferred[name]?.suggestedDistance ?? .infinity)
      {
        preferred[name] = place
      }
    }
    var seen = Set<String>()
    return results.compactMap { place in
      let chosen = preferred[CalendarNameNormalizer.normalize(place.name)] ?? place
      return seen.insert(chosen.id).inserted ? chosen : nil
    }
  }
  private func row(_ result: JournalPlace) -> some View {
    Button {
      select(result)
    } label: {
      rowLabel(result)
    }.buttonStyle(.plain)
  }

  private func rowLabel(_ place: JournalPlace) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(place.name).font(.headline)
          if !sortTerm.isEmpty && similarity(place.name, term: sortTerm) > 0.5 {
            Text("Match").font(.caption2.bold()).foregroundStyle(.green)
          }
        }
        if let meters = place.suggestedDistance {
          Text(
            meters < 1000
              ? "\(Int(meters.rounded()))m"
              : "\((meters/1000).formatted(.number.precision(.fractionLength(1))))km"
          ).font(.caption2).foregroundStyle(.secondary)
        }
        if let raw = google.first(where: { $0.placeID == place.id }) {
          HStack {
            if let rating = raw.rating {
              Label(
                rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
            }
            if let price = raw.priceLevel, price > 0 {
              Text(String(repeating: "$", count: min(4, price)))
            }
          }.font(.caption2)
        }
        if !place.cuisine.isEmpty { Text(place.cuisine).font(.caption).foregroundStyle(.secondary) }
        if !place.address.isEmpty {
          Text(place.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        if !place.award.isEmpty {
          Label(place.award, systemImage: "star.fill").font(.caption).foregroundStyle(.orange)
        }
        if place.visitCount > 0 {
          Text("\(place.visitCount) \(place.visitCount==1 ? "visit" : "visits")").font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
    }
  }
  private func similarity(_ name: String, term: String) -> Double {
    let needle = Array(term.utf16)
    let normalized = CalendarNameNormalizer.normalize(name)
    if normalized == term { return 1 }
    guard !normalized.isEmpty else { return 0 }
    let chars = Array(normalized.utf16)
    let maximum = Double(max(chars.count, needle.count))
    if normalized.contains(term) || term.contains(normalized) {
      return Double(min(chars.count, needle.count)) / maximum + 0.3
    }
    var previous = Array(0...needle.count)
    var current = previous
    for (i, char) in chars.enumerated() {
      current[0] = i + 1
      for j in needle.indices {
        current[j + 1] = min(
          current[j] + 1, previous[j + 1] + 1, previous[j] + (char == needle[j] ? 0 : 1))
      }
      swap(&previous, &current)
    }
    return 1 - Double(previous[needle.count]) / maximum
  }
  private func ranked(_ values: [JournalPlace]) -> [JournalPlace] {
    let term = sortTerm
    guard !term.isEmpty else { return values }
    var ranked: [(index: Int, place: JournalPlace, score: Double)] = []
    for (index, place) in values.enumerated() {
      ranked.append((index, place, similarity(place.name, term: term)))
    }
    ranked.sort { a, b in
      if a.score == b.score { return a.index < b.index }
      return a.score > b.score
    }
    return ranked.map { $0.place }
  }
  private func nextVisitedPage() async {
    let (name, offset) = (query, visited.count)
    do {
      let page = try await store.database.read {
        try JournalRead.searchedVisits($0, name: name, offset: offset)
      }
      try Task.checkCancellation()
      guard query == name && visited.count == offset else { return }
      visited += page
      moreVisited = page.count == 64
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
  private func googleSearch() {
    let value = query
    source = .google
    googleBusy = true
    Task {
      defer { googleBusy = false }
      do {
        let rows = try await JournalGooglePlaces.shared.search(
          query: "", latitude: latitude, longitude: longitude, apiKey: googleKey)
        if value == query {
          google = rows.filter {
            value.isEmpty
              || ($0.name + " " + ($0.formattedAddress ?? $0.vicinity ?? ""))
                .localizedCaseInsensitiveContains(value)
          }
          error = rows.isEmpty ? "No matching Google places." : nil
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func search() async {
    let savedName = query
    let (q, lat, lon) = (query.trimmingCharacters(in: .whitespacesAndNewlines), latitude, longitude)
    source = .nearby
    searching = true
    error = nil
    maps = []
    google = []
    do {
      let suggestions = self.suggested
      let (saved, places) = try await store.database.read {
        db -> ([JournalPlace], [JournalPlace]) in
        try Task.checkCancellation()
        let around: [JournalPlace]
        if let suggestions {
          around = suggestions
        } else {
          around = try db.rows(
            """
            SELECT m.*,palate_distance(m.latitude,m.longitude,?1,?2) meters FROM michelin_restaurant_spatial_index s JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
            WHERE s.maximumLatitude>=?3 AND s.minimumLatitude<=?4 AND \(JournalRead.active) AND meters <= 200 ORDER BY meters,m.id
            """, [.real(lat), .real(lon), .real(lat - 0.002), .real(lat + 0.002)]
          ).map(JournalPlace.init)
        }
        return (
          q.isEmpty ? [] : try JournalRead.searchedVisits(db, name: savedName, offset: 0), around
        )
      }
      try Task.checkCancellation()
      visited = saved
      moreVisited = saved.count == 64
      let savedIDs = Set(saved.map(\.id))
      func visible(_ p: JournalPlace) -> Bool {
        !savedIDs.contains(p.id)
          && (q.isEmpty
            || [p.name, p.cuisine, p.address].contains { $0.localizedCaseInsensitiveContains(q) })
      }
      guide = places.filter(visible)
      let nearby = (try? await JournalNearby.shared.places(latitude: lat, longitude: lon)) ?? []
      try Task.checkCancellation()
      let guideNames = Set(places.map { CalendarNameNormalizer.normalize($0.name) })
      guide += nearby.filter { p in
        visible(p) && !guideNames.contains(CalendarNameNormalizer.normalize(p.name))
          && !places.contains { $0.mapLocation.distance(from: p.mapLocation) < 30 }
      }
      if q.isEmpty {
        searching = false
        return
      }
      // Keep local results interactive while coalescing requests to Apple Maps.
      try await Task.sleep(for: .milliseconds(350))
      source = .apple
      let request = MKLocalSearch.Request()
      request.naturalLanguageQuery = q
      request.resultTypes = .pointOfInterest
      request.pointOfInterestFilter = .init(including: [
        .restaurant, .cafe, .bakery, .brewery, .winery, .foodMarket, .nightlife,
      ])
      request.region = .init(
        center: .init(latitude: lat, longitude: lon), latitudinalMeters: 2_000,
        longitudinalMeters: 2_000)
      let search = MKLocalSearch(request: request)
      let response = try await withTaskCancellationHandler {
        try await search.start()
      } onCancel: {
        search.cancel()
      }
      try Task.checkCancellation()
      let center = CLLocation(latitude: lat, longitude: lon)
      maps = preferGuide(
        response.mapItems.map {
          var place = JournalPlace(mapItem: $0)
          place.suggestedDistance = center.distance(from: place.mapLocation)
          return place
        })
    } catch {
      guard !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
    searching = false
  }
}
