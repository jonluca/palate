import MapKit
import SwiftUI

struct JournalPlacePicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateStore.self) private var store
  let latitude: Double
  let longitude: Double
  var initialQuery = ""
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

  var body: some View {
    NavigationStack {
      List {
        if !visited.isEmpty {
          Section("Previously visited") {
            ForEach(visited) { place in
              Button {
                select(place)
              } label: {
                JournalPlaceRow(place: place)
              }.buttonStyle(.plain)
            }
            if moreVisited { ProgressView().task(id: visited.last?.id) { await nextVisitedPage() } }
          }
        }
        if !guide.isEmpty {
          Section(query.isEmpty ? "Nearby restaurants" : "Michelin Guide") {
            ForEach(guide) { result in row(result) }
          }
        }
        if !maps.isEmpty { Section("Apple Maps") { ForEach(maps) { result in row(result) } } }
        if !googleKey.isEmpty {
          Section("Google Maps") {
            Button("Search Google Maps") { googleSearch() }.disabled(googleBusy)
            ForEach(google, id: \.placeID) { value in
              Button {
                googleSelect(value)
              } label: {
                VStack(alignment: .leading) {
                  Text(value.name)
                  if let address = value.formattedAddress ?? value.vicinity {
                    Text(address).font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }
            if googleBusy { ProgressView() }
          }
        }
        if searching {
          ProgressView()
        } else if visited.isEmpty && guide.isEmpty && maps.isEmpty {
          ContentUnavailableView.search(text: query)
        }
        if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
      }
      .navigationTitle("Find restaurant").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "Name or address")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .onAppear { query = initialQuery }
      .task(id: query) { await search() }
    }
  }

  private func row(_ result: JournalPlace) -> some View {
    Button {
      select(result)
    } label: {
      VStack(alignment: .leading) {
        Text(result.name).font(.headline)
        Text([result.award, result.address].filter { !$0.isEmpty }.joined(separator: " · ")).font(
          .caption
        ).foregroundStyle(.secondary)
      }
    }.buttonStyle(.plain)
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
    googleBusy = true
    Task {
      defer { googleBusy = false }
      do {
        let rows = try await JournalGooglePlaces.shared.search(
          query: value, latitude: latitude, longitude: longitude, apiKey: googleKey)
        if value == query {
          google = rows
          error = rows.isEmpty ? "No matching Google places." : nil
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func googleSelect(_ value: JournalGooglePlaces.Place) {
    googleBusy = true
    Task {
      defer { googleBusy = false }
      do {
        let detail = try await JournalGooglePlaces.shared.details(value.placeID, apiKey: googleKey)
        select(JournalPlace(google: detail ?? value))
      } catch { self.error = error.localizedDescription }
    }
  }

  private func search() async {
    let savedName = query
    let (q, lat, lon) = (query.trimmingCharacters(in: .whitespacesAndNewlines), latitude, longitude)
    searching = true
    error = nil
    maps = []
    google = []
    do {
      let (saved, places) = try await store.database.read {
        db -> ([JournalPlace], [JournalPlace]) in
        try Task.checkCancellation()
        if q.isEmpty {
          let nearby = try db.rows(
            """
            SELECT m.* FROM michelin_restaurant_spatial_index s JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
            WHERE s.minimumLatitude BETWEEN ? AND ? AND s.minimumLongitude BETWEEN ? AND ? AND \(JournalRead.active)
            ORDER BY (m.latitude-?)*(m.latitude-?)+(m.longitude-?)*(m.longitude-?) LIMIT 15
            """,
            [
              .real(lat - 0.02), .real(lat + 0.02), .real(lon - 0.03), .real(lon + 0.03),
              .real(lat), .real(lat), .real(lon), .real(lon),
            ]
          ).map(JournalPlace.init)
          return ([], nearby)
        }
        return (
          try JournalRead.searchedVisits(db, name: savedName, offset: 0),
          try JournalRead.search(db, q, unvisited: true)
        )
      }
      try Task.checkCancellation()
      visited = saved
      moreVisited = saved.count == 64
      guide = places
      // Keep local results interactive while coalescing requests to Apple Maps.
      if !q.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
      let request = MKLocalSearch.Request()
      request.naturalLanguageQuery = q.isEmpty ? "Restaurant" : q
      request.resultTypes = .pointOfInterest
      request.pointOfInterestFilter = .init(including: [
        .restaurant, .cafe, .bakery, .brewery, .winery, .foodMarket, .nightlife,
      ])
      request.region = .init(
        center: .init(latitude: lat, longitude: lon), latitudinalMeters: 4_000,
        longitudinalMeters: 4_000)
      let search = MKLocalSearch(request: request)
      let response = try await withTaskCancellationHandler {
        try await search.start()
      } onCancel: {
        search.cancel()
      }
      try Task.checkCancellation()
      var seen = Set<String>()
      maps = response.mapItems.map(JournalPlace.init(mapItem:)).filter {
        seen.insert($0.id).inserted
      }
    } catch {
      guard !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
    searching = false
  }
}
