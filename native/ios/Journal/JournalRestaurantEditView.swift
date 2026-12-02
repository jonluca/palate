import SwiftUI

struct JournalRestaurantEditView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State var place: JournalPlace
  @State private var search = false
  @State private var saving = false
  @State private var error: String?

  @AppStorage("googleMapsApiKey") private var apiKey = ""
  @State private var query = ""
  @State private var submission: UUID?
  @State private var matches: [JournalGooglePlaces.Place] = []
  @State private var loading = false
  @State private var searchFailed = false
  @State private var importing: String?
  @State private var appeared = false
  var body: some View {
    VStack(spacing: 0) {
      ZStack {
        Text("Edit Restaurant").font(.subheadline.weight(.semibold))
        HStack {
          Button("Cancel") { dismiss() }
          Spacer()
          Button("Save") { save() }.fontWeight(.semibold).disabled(
            saving || place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.foregroundStyle(PalateStyle.blue)
      }.padding(16)
      Divider()
      ScrollView {
        if search { lookup.padding(16) } else { fields.padding(16) }
      }.scrollDismissesKeyboard(.interactively)
    }.background(.black).buttonStyle(.plain)
      .onAppear {
        guard !appeared else { return }
        appeared = true
        if !apiKey.isEmpty { beginSearch() }
      }
      .task(id: submission) { if search && submission != nil { await fetch() } }
      .modifier(JournalErrorModifier(message: $error))
  }

  private var fields: some View {
    VStack(alignment: .leading, spacing: 16) {
      Button(action: beginSearch) {
        HStack(spacing: 12) {
          Image(systemName: "location.fill").foregroundStyle(.blue).frame(width: 40, height: 40)
            .background(.blue.opacity(0.15), in: .circle)
          VStack(alignment: .leading, spacing: 3) {
            Text("Import from Google Maps").font(.headline)
            Text("Search and pull restaurant info").font(.footnote).foregroundStyle(
              PalateStyle.muted)
          }
          Spacer()
          Image(systemName: "chevron.right").foregroundStyle(PalateStyle.muted)
        }.padding(16).palateCard()
      }.padding(.bottom, 8)
      field("Name", "Restaurant name", $place.name)
      field("Address", "Street address", $place.address)
      field("Cuisine Type", "e.g., Italian, Japanese, French", $place.cuisine)
      VStack(alignment: .leading, spacing: 6) {
        caption("Price Level")
        HStack {
          ForEach(1...4, id: \.self) { level in
            Button {
              place.price = level == place.price ? nil : level
            } label: {
              Text(String(repeating: "$", count: level)).font(.subheadline).frame(
                maxWidth: .infinity, minHeight: 42
              )
              .background(
                level == place.price ? PalateStyle.blue : PalateStyle.surface,
                in: .rect(cornerRadius: 8))
            }.accessibilityAddTraits(level == place.price ? .isSelected : [])
          }
        }
      }
      field("Phone", "+1 (555) 123-4567", $place.phone).keyboardType(.phonePad)
      HStack(alignment: .bottom) {
        field("Website", "https://...", $place.website).keyboardType(.URL)
          .textInputAutocapitalization(.never)
        if let url = place.websiteURL {
          Link(destination: url) {
            Image(systemName: "safari").frame(width: 48, height: 44).foregroundStyle(.blue)
              .background(PalateStyle.surface, in: .rect(cornerRadius: 8))
          }.accessibilityLabel("Open website")
        }
      }
      field("Notes", "Personal notes about this restaurant...", $place.notes, multiline: true)
      caption("QUICK ACTIONS").padding(.top, 8)
      HStack {
        Button(action: place.openInMaps) {
          Label("Open in Maps", systemImage: "map").frame(maxWidth: .infinity).padding(12)
            .background(PalateStyle.surface, in: .rect(cornerRadius: 8))
        }
        if let url = place.phoneURL {
          Link(destination: url) {
            Label("Call", systemImage: "phone").frame(maxWidth: .infinity).padding(12).background(
              PalateStyle.surface, in: .rect(cornerRadius: 8))
          }
        }
      }.font(.subheadline)
    }
  }
  private func caption(_ value: String) -> some View {
    Text(value).font(.footnote.weight(.medium)).foregroundStyle(PalateStyle.secondaryText)
  }
  private func field(
    _ name: String, _ placeholder: String, _ value: Binding<String>, multiline: Bool = false
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      caption(name)
      TextField(placeholder, text: value, axis: multiline ? .vertical : .horizontal).font(
        .system(size: 14)
      ).lineLimit(multiline ? 3...8 : 1...1)
        .padding(12).background(PalateStyle.surface, in: .rect(cornerRadius: 8)).accessibilityLabel(
          name)
    }
  }
  private func beginSearch() {
    query = place.name
    matches = []
    search = true
    submission = UUID()
  }
  private var lookup: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Button {
          search = false
          submission = nil
        } label: {
          Image(systemName: "arrow.left").frame(width: 36, height: 36)
        }.accessibilityLabel("Back to restaurant details")
        Text("Search Google Maps").font(.headline)
      }
      HStack {
        TextField("Search for restaurant...", text: $query).submitLabel(.search).onSubmit {
          submission = UUID()
        }.padding(12).background(PalateStyle.surface, in: .rect(cornerRadius: 8))
        Button {
          submission = UUID()
        } label: {
          Group { if loading { ProgressView() } else { Image(systemName: "magnifyingglass") } }
            .frame(width: 44, height: 44).background(
              PalateStyle.surface, in: .rect(cornerRadius: 8))
        }.accessibilityLabel("Search")
      }
      if !matches.isEmpty { caption("Select to import details") }
      ForEach(matches, id: \.placeID) { item in
        Button {
          Task { await apply(item) }
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text(item.name).font(.subheadline.weight(.semibold))
              Text(item.formattedAddress ?? item.vicinity ?? "").font(.footnote).foregroundStyle(
                PalateStyle.muted)
            }
            Spacer()
            if importing == item.placeID {
              ProgressView()
            } else {
              Image(systemName: "chevron.right")
            }
          }.padding(14).palateCard()
        }.disabled(importing != nil)
      }
      if searchFailed {
        Text("Couldn’t search Google Maps. Tap Search to try again.").foregroundStyle(
          PalateStyle.secondaryText)
      } else if !loading && matches.isEmpty && !query.isEmpty {
        Text("Search for a restaurant to import details").foregroundStyle(PalateStyle.muted).frame(
          maxWidth: .infinity
        ).padding(.vertical, 32)
      }
    }
  }
  private func fetch() async {
    loading = true
    searchFailed = false
    matches = []
    defer { if !Task.isCancelled { loading = false } }
    guard !apiKey.isEmpty, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return
    }
    do {
      let results = try await JournalGooglePlaces.shared.search(
        query: query, latitude: place.latitude, longitude: place.longitude, apiKey: apiKey)
      try Task.checkCancellation()
      matches = results
    } catch { if !Task.isCancelled { searchFailed = true } }
  }
  private func apply(_ match: JournalGooglePlaces.Place) async {
    importing = match.placeID
    defer { importing = nil }
    do {
      guard let detail = try await JournalGooglePlaces.shared.details(match.placeID, apiKey: apiKey) else { return }
      let found = JournalPlace(google: detail)
      place.name = found.name
      if !found.address.isEmpty { place.address = found.address }
      if !found.phone.isEmpty { place.phone = found.phone }
      if !found.website.isEmpty { place.website = found.website }
      if let price = detail.priceLevel { place.price = price }
      search = false
      submission = nil
    } catch { self.error = error.localizedDescription }
  }

  private nonisolated static func trimmed(_ value: String) -> SQLValue {
    JournalWrite.optional(value.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private func save() {
    guard !saving else { return }
    let p = place
    saving = true
    Task {
      defer { saving = false }
      do {
        try await store.database.write { db in
          try JournalWrite.register(db, p)
          try db.execute(
            """
            UPDATE restaurants SET name=?,latitude=?,longitude=?,address=?,cuisine=?,phone=?,website=?,priceLevel=?,notes=? WHERE id=?
            """,
            [
              .text(p.name.trimmingCharacters(in: .whitespacesAndNewlines)), .real(p.latitude), .real(p.longitude),
              Self.trimmed(p.address), Self.trimmed(p.cuisine),
              Self.trimmed(p.phone), Self.trimmed(p.website),
              p.price.map { .integer(Int64($0)) } ?? .null, Self.trimmed(p.notes),
              .text(p.id),
            ])
        }
        store.changed()
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
}
