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
  private enum Source { case nearby, apple, google }
  private struct Search: Equatable {
    var text = ""
    // An explicit provider or Back tap takes priority over automatic Apple Maps results.
    var provider: Source?
    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  }
  private struct Result: Identifiable, Sendable {
    let place: JournalPlace
    let score: Double
    var id: String { place.id }
  }
  @State private var search = Search()
  @State private var visited: [Result] = []
  @State private var moreVisited = false
  @State private var paging = false
  @State private var guide: [Result] = []
  @State private var remote: [Result] = []
  @State private var localError: String?
  @State private var remoteError: String?
  @State private var loadingNearby = false
  @State private var loadingProvider = false
  @AppStorage("googleMapsApiKey") private var googleKey = ""
  @State private var google = [String: JournalGooglePlaces.Place]()
  private var source: Source { search.provider ?? .nearby }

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
              ForEach(visited) { result in row(result) }
              if moreVisited {
                Button("Show More") { Task { await nextVisitedPage() } }.disabled(paging)
              }
            }
          }
          if !guide.isEmpty || !loadingNearby {
            Section("Nearby Restaurants") {
              ForEach(guide) { result in row(result) }
              if !loadingNearby && guide.isEmpty && localError == nil {
                Text("No restaurants found nearby").foregroundStyle(.secondary)
              }
            }
          }
        } else {
          let provider = source == .apple ? "Apple Maps" : "Google Maps"
          Section {
            if loadingProvider {
              ProgressView("Searching \(provider)…")
            } else if remote.isEmpty && remoteError == nil {
              Text("No matching restaurants found.").foregroundStyle(.secondary)
            }
            ForEach(remote) { result in row(result) }
          } header: {
            providerHeader("\(provider) Results")
          }
        }
        if let error = source == .nearby ? localError : remoteError {
          Text(error).font(.footnote).foregroundStyle(.secondary)
        }
      }
      .safeAreaInset(edge: .bottom) {
        if source == .nearby {
          if googleKey.isEmpty {
            Text("Set a Google Maps API key in Settings to search Google Maps").font(.footnote)
              .foregroundStyle(.secondary).padding().frame(maxWidth: .infinity).background(.bar)
          } else {
            Button("Search Google Maps Instead") { search.provider = .google }
              .buttonStyle(.bordered).padding().frame(maxWidth: .infinity)
              .background(.bar)
          }
        }
      }
      .navigationTitle("Select Restaurant").navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: Binding(
          get: { search.text },
          set: { value in
            if search.text != value { search = Search(text: value) }
          }), placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search restaurants..."
      )
      .textInputAutocapitalization(.never).autocorrectionDisabled()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
        }
      }
      .onAppear {
        if !initialQuery.isEmpty && search.text.isEmpty { search = Search(text: initialQuery) }
      }
      .task(id: search.text) { await searchNearby() }
      .task(id: search) { [search] in await searchProvider(search) }
    }
  }

  private func providerHeader(_ title: String) -> some View {
    HStack {
      Button("Back to nearby restaurants", systemImage: "chevron.left") {
        search.provider = .nearby
      }
      .labelStyle(.iconOnly)
      Text(title)
      if !sortTerm.isEmpty { Text("(sorted by match)").font(.caption) }
    }
  }
  private var sortTerm: String {
    let text = search.trimmed
    return CalendarNameNormalizer.normalize(text.isEmpty ? calendarTitle ?? "" : text)
  }
  private func preferGuide(_ results: [JournalPlace]) -> [JournalPlace] {
    var preferred = [String: JournalPlace]()
    for result in (visited + guide) where result.id.hasPrefix("michelin-") {
      let place = result.place
      let name = JournalNearby.nameKey(place.name)
      if preferred[name] == nil
        || (place.suggestedDistance ?? .infinity)
          < (preferred[name]?.suggestedDistance ?? .infinity)
      {
        preferred[name] = place
      }
    }
    var seen = Set<String>()
    return results.compactMap { place in
      let chosen = preferred[JournalNearby.nameKey(place.name)] ?? place
      return seen.insert(chosen.id).inserted ? chosen : nil
    }
  }
  private func row(_ result: Result) -> some View {
    Button {
      select(result.place)
    } label: {
      rowLabel(result.place, match: result.score > 0.5)
    }.buttonStyle(.plain)
  }

  private func rowLabel(_ place: JournalPlace, match: Bool) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(place.name).font(.headline)
          if match {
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
        if source == .google, let raw = google[place.id] {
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
  private nonisolated static func similarity(_ name: String, term: String, needle: [UInt16])
    -> Double
  {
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
  // Compute edit distance once per result, outside the main actor and SwiftUI row rendering.
  private nonisolated static func ranked(
    _ values: [JournalPlace], term: String, appendingTo previous: [Result] = []
  ) async throws -> [Result] {
    let needle = Array(term.utf16)
    var results = previous
    for place in values {
      try Task.checkCancellation()
      let score = term.isEmpty ? 0 : similarity(place.name, term: term, needle: needle)
      results.append(Result(place: place, score: score))
    }
    if !term.isEmpty { results.sort { $0.score > $1.score } }
    return results
  }
  private func nextVisitedPage() async {
    guard !paging, moreVisited else { return }
    paging = true
    defer { paging = false }
    let name = search.trimmed
    let offset = visited.count
    localError = nil
    do {
      let page = try await store.database.read {
        try JournalRead.searchedVisits($0, name: name, offset: offset)
      }
      guard search.trimmed == name, visited.count == offset else { return }
      let ranked = try await Self.ranked(page, term: sortTerm, appendingTo: visited)
      try Task.checkCancellation()
      guard search.trimmed == name, visited.count == offset else { return }
      visited = ranked
      moreVisited = page.count == 64
      let addedIDs = Set(page.map(\.id))
      guide.removeAll { addedIDs.contains($0.id) }
    } catch {
      if !Task.isCancelled, search.trimmed == name { localError = error.localizedDescription }
    }
  }
  private func searchNearby() async {
    guard !Task.isCancelled else { return }
    let (q, lat, lon) = (search.trimmed, latitude, longitude)
    let term = sortTerm
    loadingNearby = true
    defer { if !Task.isCancelled { loadingNearby = false } }
    localError = nil
    visited = []
    moreVisited = false
    guide = []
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
            SELECT m.*,palate_distance(m.latitude,m.longitude,?1,?2) suggestedDistance FROM michelin_restaurant_spatial_index s CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
            WHERE s.maximumLatitude>=?3 AND s.minimumLatitude<=?4 AND \(JournalRead.active) AND suggestedDistance <= 200 ORDER BY suggestedDistance,m.id
            """, [.real(lat), .real(lon), .real(lat - 0.002), .real(lat + 0.002)]
          ).map(JournalPlace.init)
        }
        return (
          q.isEmpty ? [] : try JournalRead.searchedVisits(db, name: q, offset: 0), around
        )
      }
      try Task.checkCancellation()
      let savedIDs = Set(saved.map(\.id))
      func visible(_ p: JournalPlace) -> Bool {
        !savedIDs.contains(p.id)
          && (q.isEmpty
            || [p.name, p.cuisine, p.address].contains { $0.localizedCaseInsensitiveContains(q) })
      }
      let first = try await Self.ranked(saved, term: term)
      let local = try await Self.ranked(places.filter(visible), term: term)
      try Task.checkCancellation()
      visited = first
      moreVisited = saved.count == 64
      guide = local
      let nearby = (try? await JournalNearby.shared.places(latitude: lat, longitude: lon)) ?? []
      try Task.checkCancellation()
      let guideNames = Set(places.map { JournalNearby.nameKey($0.name) })
      let extras = nearby.filter { p in
        visible(p) && !guideNames.contains(JournalNearby.nameKey(p.name))
          && !places.contains { $0.mapLocation.distance(from: p.mapLocation) < 30 }
      }
      if !extras.isEmpty {
        let combined = try await Self.ranked(extras, term: term, appendingTo: local)
        try Task.checkCancellation()
        let visitedIDs = Set(visited.map(\.id))
        guide = combined.filter { !visitedIDs.contains($0.id) }
      }
      guard !q.isEmpty, search.provider == nil else { return }
      // Keep local results interactive while coalescing requests to Apple Maps.
      try await Task.sleep(for: .milliseconds(350))
      if search.trimmed == q, search.provider == nil { search.provider = .apple }
    } catch {
      if !Task.isCancelled { localError = error.localizedDescription }
    }
  }

  private func searchProvider(_ key: Search) async {
    guard !Task.isCancelled, search == key else { return }
    remote = []
    google = [:]
    remoteError = nil
    guard let provider = key.provider, provider != .nearby else { return }
    let q = key.trimmed
    loadingProvider = true
    defer { if !Task.isCancelled { loadingProvider = false } }
    do {
      let places: [JournalPlace]
      if provider == .google {
        let rows = try await JournalGooglePlaces.shared.search(
          query: q, latitude: latitude, longitude: longitude, apiKey: googleKey)
        try Task.checkCancellation()
        google = Dictionary(rows.map { ($0.placeID, $0) }, uniquingKeysWith: { first, _ in first })
        places = rows.map(JournalPlace.init(google:))
      } else {
        places = try await appleSearch(q)
      }
      try Task.checkCancellation()
      let results = try await Self.ranked(preferGuide(places), term: sortTerm)
      try Task.checkCancellation()
      guard search == key else { return }
      remote = results
    } catch {
      if !Task.isCancelled, search == key { remoteError = error.localizedDescription }
    }
  }

  private func appleSearch(_ q: String) async throws -> [JournalPlace] {
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = q
    request.resultTypes = .pointOfInterest
    request.pointOfInterestFilter = .init(including: [
      .restaurant, .cafe, .bakery, .brewery, .winery, .foodMarket, .nightlife,
    ])
    request.region = .init(
      center: .init(latitude: latitude, longitude: longitude), latitudinalMeters: 2_000,
      longitudinalMeters: 2_000)
    let search = MKLocalSearch(request: request)
    let response = try await withTaskCancellationHandler {
      try await search.start()
    } onCancel: {
      search.cancel()
    }
    try Task.checkCancellation()
    let center = CLLocation(latitude: latitude, longitude: longitude)
    return response.mapItems.map {
      var place = JournalPlace(mapItem: $0)
      place.suggestedDistance = center.distance(from: place.mapLocation)
      return place
    }
  }
}
