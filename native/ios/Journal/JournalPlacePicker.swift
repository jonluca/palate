import MapKit
import SwiftUI

struct JournalPlacePicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateStore.self) private var store
  let latitude: Double
  let longitude: Double
  var calendarTitle: String?
  let suggested: [JournalPlace]
  let select: (JournalPlace) -> Void

  private enum Provider: String { case apple = "Apple Maps", google = "Google Maps" }
  private enum Source {
    case automatic, nearby
    case maps(Provider, Result<[Match], Error>?)

    var provider: Provider? {
      if case .maps(let provider, _) = self { return provider }
      return nil
    }
  }
  private struct Match: Identifiable, Sendable {
    let place: JournalPlace
    let score: Double
    let google: JournalGooglePlaces.Place?
    var id: String { place.id }
  }
  private enum Paging { case more, loading, done }
  @State private var text = ""
  @State private var source = Source.automatic
  @State private var visited: [Match] = []
  @State private var paging = Paging.done
  @State private var guide: [Match] = []
  @State private var loading = true
  @State private var localError: String?
  @AppStorage("googleMapsApiKey") private var googleKey = ""
  private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var sortTerm: String { query.isEmpty ? calendarTitle ?? "" : query }

  var body: some View {
    NavigationStack {
      List {
        if let calendarTitle {
          Text("Calendar: \(CalendarMatchName.event(calendarTitle).display)").font(.footnote)
            .foregroundStyle(.secondary)
        }
        if case .maps(let provider, let result) = source {
          Section {
            switch result {
            case nil: ProgressView("Searching \(provider.rawValue)…")
            case .failure(let error): Text(error.localizedDescription).font(.footnote).foregroundStyle(.secondary)
            case .success(let places):
              if places.isEmpty { Text("No matching restaurants found.").foregroundStyle(.secondary) }
              ForEach(places, content: row)
            }
          } header: {
            HStack {
              Button("Back to nearby restaurants", systemImage: "chevron.left") {
                source = .nearby
              }.labelStyle(.iconOnly)
              Text("\(provider.rawValue) Results")
              if !sortTerm.isEmpty { Text("(sorted by match)").font(.caption) }
            }
          }
        } else {
          if !visited.isEmpty {
            Section("Your Restaurants") {
              ForEach(visited, content: row)
              if paging != .done {
                Button("Show More") { Task { await loadVisited() } }.disabled(paging == .loading)
              }
            }
          }
          if !guide.isEmpty || !loading {
            Section("Nearby Restaurants") {
              ForEach(guide, content: row)
              if guide.isEmpty && localError == nil {
                Text("No restaurants found nearby").foregroundStyle(.secondary)
              }
            }
          }
          if let localError { Text(localError).font(.footnote).foregroundStyle(.secondary) }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if source.provider == nil {
          Group {
            if googleKey.isEmpty {
              Text("Set a Google Maps API key in Settings to search Google Maps")
                .font(.footnote).foregroundStyle(.secondary)
            } else {
              Button("Search Google Maps Instead") { source = .maps(.google, nil) }.buttonStyle(.bordered)
            }
          }.padding().frame(maxWidth: .infinity).background(.bar)
        }
      }
      .navigationTitle("Select Restaurant").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search restaurants...")
      .textInputAutocapitalization(.never).autocorrectionDisabled()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
        }
      }
      .onChange(of: text) { source = .automatic }
      .task(id: text) { await searchNearby() }
      .task(id: source.provider) { if let provider = source.provider { await search(provider) } }
    }
  }

  private func row(_ result: Match) -> some View {
    let place = result.place
    return Button { select(place) } label: {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(place.name).font(.headline)
            if result.score > 0.5 {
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
          if let raw = result.google {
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
            Text(JournalStats.visitCount(place.visitCount)).font(.caption2)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
      }
    }.buttonStyle(.plain)
  }

  @concurrent private static func ranked(
    _ values: [JournalPlace], term: String, appendingTo previous: [Match] = [],
    google: [String: JournalGooglePlaces.Place] = [:]
  ) async throws -> [Match] {
    let search = JournalPlaceSearch(term)
    var results = previous
    results.reserveCapacity(previous.count + values.count)
    for place in values {
      try Task.checkCancellation()
      results.append(Match(place: place, score: search.score(place.name), google: google[place.id]))
    }
    if !search.isEmpty { results.sort { $0.score > $1.score } }
    return results
  }

  private func loadVisited() async {
    guard !Task.isCancelled, paging == .more else { return }
    paging = .loading
    localError = nil
    let name = query, previous = visited, term = sortTerm
    do {
      let page = try await store.database.read {
        try JournalRead.searchedVisits($0, name: name, offset: previous.count)
      }
      let results = try await Self.ranked(page, term: term, appendingTo: previous)
      guard !Task.isCancelled, query == name, visited.count == previous.count else { return }
      visited = results
      paging = page.count == 64 ? .more : .done
      let added = Set(page.map(\.id))
      guide.removeAll { added.contains($0.id) }
    } catch {
      guard !Task.isCancelled, query == name else { return }
      localError = error.localizedDescription
      paging = .more
    }
  }

  private func searchNearby() async {
    guard !Task.isCancelled else { return }
    let name = query, term = sortTerm
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    visited = []
    guide = []
    paging = .more
    await loadVisited()
    guard !Task.isCancelled, localError == nil else { return }
    func visible(_ place: JournalPlace) -> Bool {
      name.isEmpty || [place.name, place.cuisine, place.address].contains { $0.localizedCaseInsensitiveContains(name) }
    }
    do {
      let local = try await Self.ranked(suggested.filter(visible), term: term)
      try Task.checkCancellation()
      let saved = Set(visited.map(\.id))
      guide = local.filter { !saved.contains($0.id) }
      let nearby = try? await JournalNearby.shared.places(latitude: latitude, longitude: longitude)
      try Task.checkCancellation()
      let extras = JournalNearby.extraPlaces((nearby ?? []).filter(visible), near: suggested)
      if !extras.isEmpty {
        let combined = try await Self.ranked(extras, term: term, appendingTo: local)
        try Task.checkCancellation()
        let current = Set(visited.map(\.id))
        guide = combined.filter { !current.contains($0.id) }
      }
      // An explicit provider or Back tap wins over the automatic Apple Maps search.
      guard !name.isEmpty, case .automatic = source else { return }
      try await Task.sleep(for: .milliseconds(350))
      if query == name, case .automatic = source { source = .maps(.apple, nil) }
    } catch {
      if !Task.isCancelled { localError = error.localizedDescription }
    }
  }

  private func search(_ provider: Provider) async {
    let name = query, term = sortTerm
    let result: Result<[Match], Error>
    do {
      let places: [JournalPlace]
      var google: [String: JournalGooglePlaces.Place] = [:]
      switch provider {
      case .google:
        let rows = try await JournalGooglePlaces.shared.search(
          query: name, latitude: latitude, longitude: longitude, apiKey: googleKey)
        google = Dictionary(uniqueKeysWithValues: rows.map { ($0.placeID, $0) })
        places = rows.map(JournalPlace.init(google:))
      case .apple: places = try await appleSearch(name)
      }
      let local = visited.map(\.place) + guide.map(\.place)
      let preferred = JournalNearby.preferGuide(local, for: places)
      result = .success(try await Self.ranked(preferred, term: term, google: google))
    } catch {
      result = .failure(error)
    }
    guard !Task.isCancelled, name == query, source.provider == provider else { return }
    source = .maps(provider, result)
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
    return response.mapItems.map { JournalPlace(mapItem: $0, distanceFrom: center) }
  }
}
