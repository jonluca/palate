import SwiftUI

struct JournalRestaurantEditView: View {
  private typealias Match = JournalGooglePlaces.Place
  private enum Screen {
    case start, fields, searching(String), failed
    case results([Match], importing: String? = nil)

    var importing: String? {
      guard case .results(_, let id) = self else { return nil }
      return id
    }
  }

  @State var place: JournalPlace
  private var editor = JournalEditor()
  @AppStorage("googleMapsApiKey") private var apiKey = ""
  @State private var screen = Screen.start
  @State private var query = ""

  var body: some View {
    NavigationStack {
      Form {
        switch screen {
        case .start, .fields: fields
        case .searching(let term):
          searchBar
          ProgressView("Searching Google Maps…").task(id: term) { await search(term) }
        case .failed:
          searchBar
          Text("Couldn’t search Google Maps. Tap Search to try again.")
        case .results(let matches, let id):
          searchBar
          Section(matches.isEmpty ? "Search for a restaurant to import details" : "Select to import details") {
            ForEach(matches, id: \.placeID) { match in
              Button { screen = .results(matches, importing: match.placeID) } label: {
                HStack {
                  VStack(alignment: .leading) {
                    Text(match.name).fontWeight(.semibold)
                    Text(match.formattedAddress ?? match.vicinity ?? "").font(.footnote).foregroundStyle(.secondary)
                  }
                  Spacer()
                  if id == match.placeID { ProgressView() } else { Image(systemName: "chevron.right") }
                }
              }.buttonStyle(.plain)
            }
          }.disabled(id != nil)
        }
      }.scrollDismissesKeyboard(.interactively)
        .navigationTitle("Edit Restaurant").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editor.dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              editor.save { [place] in try JournalWrite.register($0, place, editing: true) }
            }.disabled(screen.importing != nil || place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
    }.disabled(editor.saving).interactiveDismissDisabled(editor.saving).modifier(editor.alert)
      .onAppear { if case .start = screen, !apiKey.isEmpty { beginSearch() } }
      .task(id: screen.importing) {
        guard case .results(let matches, let id?) = screen else { return }
        do {
          guard let detail = try await JournalGooglePlaces.shared.details(id, apiKey: apiKey) else {
            throw StorageError("No details were found for this restaurant.")
          }
          guard !Task.isCancelled, screen.importing == id else { return }
          let found = JournalPlace(google: detail)
          place.name = found.name
          if !found.address.isEmpty { place.address = found.address }
          if !found.phone.isEmpty { place.phone = found.phone }
          if !found.website.isEmpty { place.website = found.website }
          place.price = found.price ?? place.price
          screen = .fields
        } catch {
          guard !Task.isCancelled, screen.importing == id else { return }
          screen = .results(matches)
          editor.error = error.localizedDescription
        }
      }
  }

  @ViewBuilder private var fields: some View {
    Button("Import from Google Maps", systemImage: "location.fill", action: beginSearch)
      .accessibilityHint("Search and pull restaurant info")
    Section("Name") { TextField("Restaurant name", text: $place.name) }
    Section("Address") { TextField("Street address", text: $place.address) }
    Section("Cuisine Type") { TextField("e.g., Italian, Japanese, French", text: $place.cuisine) }
    Section("Price Level") {
      HStack {
        ForEach(1...4, id: \.self) { level in
          let selected = level == place.price
          Button { place.price = selected ? nil : level } label: {
            Text(String(repeating: "$", count: level)).frame(maxWidth: .infinity)
          }.tint(selected ? PalateStyle.blue : .gray).accessibilityAddTraits(selected ? .isSelected : [])
        }
      }.buttonStyle(.bordered)
    }
    Section("Phone") { TextField("+1 (555) 123-4567", text: $place.phone).keyboardType(.phonePad) }
    Section("Website") {
      HStack {
        TextField("https://...", text: $place.website).keyboardType(.URL).textInputAutocapitalization(.never)
        if let url = place.websiteURL {
          Link("Open website", destination: url).buttonStyle(.borderless)
        }
      }
    }
    Section("Notes") {
      TextField("Personal notes about this restaurant...", text: $place.notes, axis: .vertical).lineLimit(3...8)
    }
    Section("Quick Actions") {
      Button("Open in Maps", systemImage: "map", action: place.openInMaps)
      if let url = place.phoneURL { Link(destination: url) { Label("Call", systemImage: "phone") } }
    }
  }

  private func beginSearch() {
    guard !apiKey.isEmpty else {
      editor.error = "Set a Google Maps API key in Settings to import restaurant details."
      return
    }
    query = place.name
    screen = .searching(query)
  }

  private var searchBar: some View {
    Section("Search Google Maps") {
      Button("Back to restaurant details", systemImage: "arrow.left") { screen = .fields }
      HStack {
        TextField("Search for restaurant...", text: $query).submitLabel(.search)
          .onSubmit { screen = .searching(query) }
        Button("Search", systemImage: "magnifyingglass") { screen = .searching(query) }
          .buttonStyle(.borderless).labelStyle(.iconOnly)
      }
    }
  }

  private func search(_ term: String) async {
    do {
      guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        screen = .results([])
        return
      }
      let matches = try await JournalGooglePlaces.shared.search(
        query: term, latitude: place.latitude, longitude: place.longitude, apiKey: apiKey)
      guard !Task.isCancelled, case .searching(term) = screen else { return }
      screen = .results(matches)
    } catch {
      if !Task.isCancelled, case .searching(term) = screen { screen = .failed }
    }
  }
}
