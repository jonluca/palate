import MapKit
import SwiftUI

struct JournalVisitView: View {
  private struct GalleryPhoto: Identifiable {
    let id: String
  }
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  let id: String
  var initialPhotoIndex: Int? = nil
  var initialAssetID: String? = nil
  @State private var visit: JournalVisit?
  @State private var ids: [String] = []
  @State private var gallery: GalleryPhoto?
  @State private var openedInitialPhoto = false
  @State private var guide: [JournalPlace] = []
  @State private var maps: [JournalPlace] = []
  @State private var selected: JournalPlace?
  @State private var labelDetails = false
  @State private var videos = [String: Double]()
  @State private var events: [CalendarMatchingEvent] = []
  @State private var labels: [String] = []
  @State private var foodLabels: [String] = []
  @State private var notes = ""
  @State private var search = false
  @State private var merge = false
  @State private var ignore = false
  @State private var ready = false
  @State private var saving = false
  @State private var error: String?

  var body: some View {
    List {
      if let v = visit {
        Section {
          Text(v.title).font(.title.bold())
          Text(JournalTimeZone.date(v, long: true, range: true))
          if !v.award.isEmpty { Label(v.award, systemImage: "star.fill").foregroundStyle(.orange) }
          if let restaurantID = v.restaurantID {
            NavigationLink("Restaurant details") { JournalRestaurantView(id: restaurantID) }
          }
          LabeledContent("Status", value: v.status.capitalized)
          Button {
            MKMapItem(
              placemark: .init(coordinate: .init(latitude: v.latitude, longitude: v.longitude))
            ).openInMaps()
          } label: {
            Label(v.location ?? "Open location in Maps", systemImage: "mappin")
          }
        }
        if v.status == "pending" && (!events.isEmpty || v.event != nil) {
          Section("Calendar events") {
            if events.isEmpty, let event = v.event {
              Label(CalendarTitleCleaner.cleanEventTitle(event), systemImage: "calendar")
              if let location = v.location { Text(location).foregroundStyle(.secondary) }
            }
            ForEach(events, id: \.id) { event in
              VStack(alignment: .leading) {
                Label(CalendarTitleCleaner.cleanEventTitle(event.title), systemImage: "calendar")
                if let location = event.location, !location.contains("http") {
                  Text(location).font(.footnote).foregroundStyle(.secondary)
                }
              }
            }
          }
        }
        if v.status == "pending" {
          let options = JournalNearby.options(guide: guide, maps: maps, visit: v)
          let suggestions = options.places
          let choice = selected ?? options.recommended
          Section("Suggested restaurant") {
            ForEach(suggestions) { place in
              Button {
                selected = place
              } label: {
                HStack {
                  JournalPlaceRow(place: place)
                  Spacer()
                  Image(systemName: choice?.id == place.id ? "checkmark.circle.fill" : "circle")
                }
              }.buttonStyle(.plain)
            }
            if let p = choice, !suggestions.contains(where: { $0.id == p.id }) {
              Label(p.name, systemImage: "checkmark.circle.fill")
            }
            if let chosen = choice {
              Button("Find another restaurant") { search = true }
              Button("Confirm \(chosen.name)") {
                mutate(leave: true, event: "visit_confirmed") { db in
                  try JournalWrite.confirm(db, visitID: v.id, date: v.start, place: chosen)
                }
              }.disabled(saving)
            } else {
              Button("Find restaurant") { search = true }
            }
            Button("Skip visit", role: .destructive) {
              mutate(leave: true, event: "visit_rejected") {
                try JournalWrite.status($0, v.id, "rejected")
              }
            }.disabled(saving)
            Button("Ignore this location", role: .destructive) { ignore = true }.disabled(saving)
          }
        }
        JournalVisitPhotos(visit: v, ids: ids, videos: videos) { gallery = GalleryPhoto(id: $0) }
        Section("Notes") {
          TextField("Add visit notes", text: $notes, axis: .vertical).lineLimit(2...12)
          if notes != v.notes {
            Button("Save notes") {
              let n = notes
              mutate {
                try $0.execute(
                  "UPDATE visits SET notes=?,updatedAt=? WHERE id=?",
                  [JournalWrite.optional(n), JournalWrite.now, .text(v.id)])
              }
            }.disabled(saving)
          }
        }
        Section {
          if v.status != "pending" {
            Button("Return to review") { mutate { try JournalWrite.status($0, v.id, "pending") } }
              .disabled(saving)
          }
          Button("Merge with another visit") { merge = true }
          DisclosureGroup("Nitty gritty", isExpanded: $labelDetails) {
            PhotoVisitAnalysisButton(visitID: v.id)
            if !foodLabels.isEmpty {
              Text("Food · " + foodLabels.joined(separator: ", ")).font(.footnote)
            }
            if !labels.isEmpty { Text(labels.joined(separator: ", ")).font(.footnote) }
          }
        }
      } else if ready {
        ContentUnavailableView("Visit unavailable", systemImage: "fork.knife")
      } else {
        ProgressView()
      }
    }
    .navigationTitle("Visit details").navigationBarTitleDisplayMode(.inline)
    .fullScreenCover(item: $gallery) { photo in
      PhotoGalleryView(assetIDs: ids, initialID: photo.id)
    }
    .onChange(of: ids.first, initial: true) {
      guard !openedInitialPhoto, !ids.isEmpty else { return }
      if let initialAssetID, ids.contains(initialAssetID) {
        gallery = GalleryPhoto(id: initialAssetID)
        openedInitialPhoto = true
      } else if let initialPhotoIndex, ids.indices.contains(initialPhotoIndex) {
        gallery = GalleryPhoto(id: ids[initialPhotoIndex])
        openedInitialPhoto = true
      }
    }
    .task(id: store.revision) { await load() }
    .task(id: id) {
      PalateReporting.screen("visit")
      PalateReporting.event("visit_viewed")
    }
    .task(id: [String(labelDetails), String(store.revision)]) {
      if labelDetails { await loadLabels() }
    }
    .task(id: visit?.start) {
      guard let v = visit, v.status == "pending", PalateCalendar.authorized else {
        events = []
        return
      }
      let candidates = await PalateCalendar.shared.records(
        start: v.start.timeIntervalSince1970 * 1000 - 1_800_000,
        end: v.end.timeIntervalSince1970 * 1000 + 1_800_000)
      guard !Task.isCancelled else { return }
      var seen = Set<String>()
      events = candidates.filter {
        seen.insert(CalendarTitleCleaner.cleanEventTitle($0.title).lowercased()).inserted
      }
    }
    .task(id: visit?.id) {
      guard let v = visit, v.status == "pending" else { return }
      if let results = try? await JournalNearby.shared.places(
        latitude: v.latitude, longitude: v.longitude), !Task.isCancelled
      {
        maps = results
      }
    }
    .sheet(isPresented: $search) {
      if let visit {
        JournalPlacePicker(latitude: visit.latitude, longitude: visit.longitude) { p in
          search = false
          mutate(leave: true, event: "visit_confirmed") { db in
            try JournalWrite.confirm(db, visitID: visit.id, date: visit.start, place: p)
          }
        }
      }
    }
    .sheet(isPresented: $merge) { if let visit { JournalMergeView(visit: visit) } }
    .confirmationDialog(
      "Ignore visits within 100 meters?", isPresented: $ignore, titleVisibility: .visible
    ) {
      Button("Ignore location", role: .destructive) {
        if let visit { mutate(leave: true) { try JournalWrite.ignore($0, visit: visit) } }
      }
    } message: {
      Text("Palate will skip pending and future visits at this location.")
    }
    .modifier(JournalErrorModifier(message: $error))
  }
  private func mutate(
    leave: Bool = false, event: String? = nil,
    _ body: @escaping @Sendable (SQLiteConnection) throws -> Void
  ) {
    guard !saving else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        try await store.database.write(body)
        store.changed()
        if let event { PalateReporting.event(event) }
        if leave { dismiss() }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func load() async {
    let id = id
    do {
      let (v, photos, places, clips) = try await store.database.read { db in
        let args = [SQLValue.text(id)]
        let v = try db.rows("\(JournalRead.visitSQL) WHERE v.id=?", args).first.map(
          JournalVisit.init)
        let assets = try db.rows(
          "SELECT id,mediaType,duration FROM photos WHERE visitId=? ORDER BY creationTime,id", args)
        let photos = assets.compactMap { $0.string("id") }
        let clips = Dictionary(
          uniqueKeysWithValues: assets.compactMap { row -> (String, Double)? in
            guard row.string("mediaType") == "video", let id = row.string("id") else { return nil }
            return (id, row.double("duration") ?? 0)
          })
        var places = try db.rows(
          "SELECT m.* FROM visit_suggested_restaurants s JOIN michelin_restaurants m ON m.id=s.restaurantId WHERE s.visitId=? ORDER BY s.distance,m.id",
          args
        ).map(JournalPlace.init)
        if let suggested = v?.suggestedID, !places.contains(where: { $0.id == suggested }),
          let place = try JournalRead.place(db, id: suggested)
        {
          places.insert(place, at: 0)
        }
        return (v, photos, places, clips)
      }
      try Task.checkCancellation()
      if visit == nil || notes == visit?.notes { notes = v?.notes ?? "" }
      visit = v
      ids = photos
      guide = places
      videos = clips
      ready = true
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
  private func loadLabels() async {
    let visitID = id
    do {
      let (food, all) = try await store.database.read { db in
        func labels(_ column: String) throws -> [SQLRow] {
          try db.rows(
            """
            SELECT json_extract(j.value,'$.label') label,max(json_extract(j.value,'$.confidence')) confidence,count(*) n
            FROM photos p,json_each(CASE WHEN json_valid(p.\(column)) THEN p.\(column) END) j WHERE p.visitId=?
            GROUP BY label ORDER BY confidence DESC,n DESC,label
            """, [.text(visitID)])
        }
        func format(_ row: SQLRow) -> String {
          "\(row.string("label") ?? "") \(Int((row.double("confidence") ?? 0)*100))% ×\(row.int("n") ?? 0)"
        }
        let food = try labels("foodLabels")
        let names = Set(food.compactMap { $0.string("label")?.lowercased() })
        return (
          food.map(format),
          try labels("allLabels").filter { !names.contains($0.string("label")?.lowercased() ?? "") }
            .map(format)
        )
      }
      try Task.checkCancellation()
      foodLabels = food
      labels = all
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }

}
