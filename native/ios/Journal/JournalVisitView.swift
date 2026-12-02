import MapKit
import SwiftUI

struct JournalVisitView: View {
  let id: String
  var initialPhotoIndex: Int?
  var initialAssetID: String?

  private struct Destination: Hashable {
    let visit: String, index: Int?, asset: String?
  }

  var body: some View {
    JournalVisitContent(
      id: id, initialPhotoIndex: initialPhotoIndex, initialAssetID: initialAssetID
    )
    .id(Destination(visit: id, index: initialPhotoIndex, asset: initialAssetID))
  }
}

private struct JournalVisitContent: View {
  private static let locationNames: NSCache<NSString, NSString> = {
    let cache = NSCache<NSString, NSString>()
    cache.countLimit = 512
    return cache
  }()
  private struct VisitLabel: Decodable {
    let label: String
    let confidence: Double
  }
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
  @State private var primary: JournalPlace?
  @State private var guide: [JournalPlace] = []
  @State private var maps: [JournalPlace] = []
  @State private var selected: JournalPlace?
  @State private var labelDetails = false
  @State private var showAllLabels = false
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
  @State private var editingNotes = false
  @State private var unscanned = 0
  @State private var hasLabels = false
  @State private var locality: String?
  @State private var photoTimeZone: TimeZone?
  @FocusState private var notesFocused: Bool
  @State private var error: String?
  @State private var feedback: String?

  var body: some View {
    ScrollView {
      if let v = visit {
        VStack(alignment: .leading, spacing: 18) {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              badge(
                v.status.capitalized,
                v.status == "pending" ? .orange : v.status == "confirmed" ? .green : .red)
              if v.food { badge("🍽️ Food", .orange) }
            }
            let name =
              v.name ?? v.suggestion ?? v.event.map(CalendarTitleCleaner.cleanEventTitle)
              ?? locality ?? "Unknown Location"
            if let id = v.restaurantID {
              NavigationLink {
                JournalRestaurantView(id: id)
              } label: {
                Text(name).font(.largeTitle.bold()).multilineTextAlignment(.leading)
              }.buttonStyle(.plain)
            } else {
              Text(name).font(.largeTitle.bold())
            }
            if let primary,
              let display = awardLabel(
                v.status == "confirmed" && !(v.originalAward ?? "").isEmpty
                  ? v.originalAward ?? primary.award : primary.award)
            {
              Label(
                display,
                systemImage: v.award.localizedCaseInsensitiveContains("star")
                  ? "star.fill" : "fork.knife"
              ).font(.subheadline).foregroundStyle(.orange)
            }
            Text(dateLabel(v)).font(.body).foregroundStyle(.secondary)
          }
          if v.status == "pending" {
            if !events.isEmpty
              || !(v.event ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
              calendarCard(v)
            }
            pendingCards(v)
          }
          JournalVisitPhotos(visit: v, ids: ids, videos: videos, feedback: { feedback = $0 }) {
            gallery = GalleryPhoto(id: $0)
          }
          notesCard(v)
          if v.status != "pending" {
            HStack(spacing: 20) {
              Button {
                mutate(success: "Visit returned to review") {
                  try JournalWrite.status($0, v.id, "pending")
                }
              } label: {
                Label("Reset to Pending", systemImage: "arrow.clockwise")
              }
              Button {
                merge = true
              } label: {
                Label("Merge Visits", systemImage: "arrow.triangle.merge")
              }
            }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain).disabled(saving)
              .frame(maxWidth: .infinity)
          }
          if unscanned > 0 || hasLabels {
            Button {
              withAnimation { labelDetails.toggle() }
            } label: {
              HStack {
                Text("Advanced")
                Image(systemName: labelDetails ? "chevron.up" : "chevron.down")
              }.font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }.buttonStyle(.plain)
            if labelDetails {
              if unscanned > 0 {
                VStack(alignment: .leading, spacing: 8) {
                  Label("Food Detection", systemImage: "viewfinder").font(.subheadline)
                  PhotoVisitAnalysisButton(visitID: v.id)
                  Text("\(unscanned) of \(ids.count) photos haven't been scanned for food").font(
                    .caption
                  ).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
              }
              if v.food && !foodLabels.isEmpty {
                labelCard("Food Detected", "fork.knife", foodLabels, .orange)
              }
              if !labels.isEmpty {
                Button {
                  withAnimation { showAllLabels.toggle() }
                } label: {
                  VStack {
                    labelCard(
                      "All Image Labels (\(labels.count))", "photo.stack",
                      showAllLabels ? labels : Array(labels.prefix(5)), .purple)
                    if !showAllLabels && labels.count > 5 {
                      Text("Tap to see \(labels.count-5) more labels").font(.caption)
                        .foregroundStyle(.secondary)
                    }
                  }
                }.buttonStyle(.plain)
              }
            }
          }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      } else if ready {
        ContentUnavailableView {
          Label("Visit Not Found", systemImage: "fork.knife")
        } description: {
          Text("This visit doesn't exist or has been deleted.")
        } actions: {
          Button("Go Back") { dismiss() }
        }
      } else {
        ProgressView().padding()
      }
    }.scrollDismissesKeyboard(.interactively).navigationTitle("Visit Details")
      .navigationBarTitleDisplayMode(.inline).toolbar(
        .hidden, for: .tabBar
      )
      .fullScreenCover(item: $gallery) { PhotoGalleryView(assetIDs: ids, initialID: $0.id) }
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
      .task(id: visit?.id) {
        guard let v = visit, v.name == nil, v.suggestion == nil, v.event == nil,
          CLLocationCoordinate2DIsValid(.init(latitude: v.latitude, longitude: v.longitude))
        else { return }
        let key = "\(Locale.current.identifier)/\(v.latitude)/\(v.longitude)" as NSString
        if let cached = Self.locationNames.object(forKey: key) {
          locality = cached as String
          return
        }
        guard
          let mark = try? await CLGeocoder().reverseGeocodeLocation(
            .init(latitude: v.latitude, longitude: v.longitude)
          ).first, !Task.isCancelled
        else { return }
        let parts = [
          mark.subAdministrativeArea ?? mark.thoroughfare ?? mark.subLocality,
          mark.locality ?? mark.administrativeArea,
        ].compactMap { $0 }.filter { !$0.isEmpty }
        let name = parts.isEmpty ? mark.country : parts.joined(separator: ", ")
        if let name {
          Self.locationNames.setObject(name as NSString, forKey: key)
          locality = name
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
      .task(id: visit.map { "\($0.id)-\($0.status)" }) {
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
      .task(id: visit.map { "\($0.id)-\($0.status)" }) {
        guard let v = visit, v.status == "pending", v.name == nil else {
          maps = []
          return
        }
        if let results = try? await JournalNearby.shared.places(
          latitude: v.latitude, longitude: v.longitude), !Task.isCancelled
        {
          maps = results
        }
      }
      .sheet(isPresented: $search) {
        if let visit {
          JournalPlacePicker(
            latitude: visit.latitude, longitude: visit.longitude, calendarTitle: visit.event,
            suggested: guide
          ) { p in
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
      .overlay(alignment: .bottom) {
        if let feedback {
          Text(feedback).font(.footnote.weight(.medium)).padding(.horizontal, 16).padding(
            .vertical, 10
          ).background(.regularMaterial, in: .capsule).padding(.bottom, 6).accessibilityAddTraits(
            .isStaticText)
        }
      }
      .task(id: feedback) {
        guard feedback != nil else { return }
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { feedback = nil }
      }
      .modifier(JournalErrorModifier(message: $error))
  }
  private func mutate(
    leave: Bool = false, event: String? = nil, success: String? = nil,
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
        if let success { feedback = success }
        if leave { dismiss() }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func load() async {
    let id = id
    do {
      let (v, suggested, photos, places, clips, awaiting, hasDetails, zone) =
        try await store.database.read {
          db in
          let args = [SQLValue.text(id)]
          let v = try db.rows("\(JournalRead.visitSQL) WHERE v.id=?", args).first.map(
            JournalVisit.init)
          let assets = try db.rows(
            """
            SELECT p.id,p.mediaType,p.duration,p.foodDetected,p.latitude,p.longitude,
             (CASE WHEN json_valid(p.allLabels) THEN json_array_length(p.allLabels)>0 ELSE 0 END
               OR (?2 IS 1 AND p.foodDetected=1 AND CASE WHEN json_valid(p.foodLabels) THEN json_array_length(p.foodLabels)>0 ELSE 0 END)) hasLabels
            FROM photos p WHERE p.visitId=?1 ORDER BY \(JournalRead.photoOrder)
            """, args + [.integer(v?.food == true ? 1 : 0)])
          let photos = assets.compactMap { $0.string("id") }
          let clips = Dictionary(
            uniqueKeysWithValues: assets.compactMap { row -> (String, Double)? in
              guard row.string("mediaType") == "video", let id = row.string("id") else {
                return nil
              }
              return (id, row.double("duration") ?? 0)
            })
          let places = try db.rows(
            "SELECT m.*,s.distance suggestedDistance FROM visit_suggested_restaurants s JOIN michelin_restaurants m ON m.id=s.restaurantId WHERE s.visitId=? ORDER BY s.distance",
            args
          ).map(JournalPlace.init)
          let suggested = try v?.suggestedID.flatMap { id in
            try db.rows("SELECT * FROM michelin_restaurants WHERE id=?", [.text(id)]).first.map(
              JournalPlace.init)
          }
          let point = assets.first { $0.double("latitude") != nil && $0.double("longitude") != nil }
          let zone = point.flatMap { row -> TimeZone? in
            guard let lat = row.double("latitude"), let lon = row.double("longitude") else {
              return nil
            }
            return JournalTimeZone.find(latitude: lat, longitude: lon)
          }
          return (
            v, suggested, photos, places, clips,
            assets.filter { $0.int("foodDetected") == nil }.count,
            assets.contains { $0.int("hasLabels") == 1 }, zone
          )
        }
      try Task.checkCancellation()
      if visit == nil || notes == visit?.notes { notes = v?.notes ?? "" }
      primary = suggested
      visit = v
      ids = photos
      guide = places
      videos = clips
      unscanned = awaiting
      hasLabels = hasDetails
      photoTimeZone = zone
      ready = true
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
  private func loadLabels() async {
    let visitID = id
    do {
      let (food, all) = try await store.database.read { db in
        var food = [String: Double]()
        var other = [String: Double]()
        var foodOrder = [String]()
        var otherOrder = [String]()
        var foodNames = Set<String>()
        let decoder = JSONDecoder()
        func decode(_ row: SQLRow, _ column: String) -> [VisitLabel] {
          guard let data = row.string(column) else { return [] }
          return (try? decoder.decode([VisitLabel].self, from: Data(data.utf8))) ?? []
        }
        try db.forEach(
          """
          SELECT p.foodDetected,p.foodLabels,p.allLabels FROM photos p WHERE p.visitId=?
          ORDER BY \(JournalRead.photoOrder)
          """, [.text(visitID)]
        ) { row in
          try Task.checkCancellation()
          for item in decode(row, "foodLabels") {
            foodNames.insert(item.label.lowercased())
            if row.int("foodDetected") == 1 {
              if food[item.label] == nil { foodOrder.append(item.label) }
              food[item.label] = max(food[item.label] ?? item.confidence, item.confidence)
            }
          }
          for item in decode(row, "allLabels") {
            if other[item.label] == nil { otherOrder.append(item.label) }
            other[item.label] = max(other[item.label] ?? item.confidence, item.confidence)
          }
        }
        func formatted(_ order: [String], _ values: [String: Double], limit: Int) -> [String] {
          order.sorted { (values[$0] ?? 0) > (values[$1] ?? 0) }.prefix(limit).map {
            "\($0) \(Int(((values[$0] ?? 0)*100).rounded()))%"
          }
        }
        return (
          formatted(foodOrder, food, limit: 8),
          formatted(
            otherOrder.filter { !foodNames.contains($0.lowercased()) }, other, limit: other.count)
        )
      }
      try Task.checkCancellation()
      foodLabels = food
      labels = all
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }

  private func badge(_ text: String, _ color: Color) -> some View {
    Text(text).font(.caption.weight(.semibold)).foregroundStyle(color).padding(.horizontal, 9)
      .padding(.vertical, 4).background(color.opacity(0.14), in: .capsule)
  }
  private func awardLabel(_ text: String) -> String? {
    let count = JournalPlace.stars(text)
    if count > 0 { return "\(count) Michelin \(count == 1 ? "Star" : "Stars")" }
    if text.localizedCaseInsensitiveContains("bib") { return "Bib Gourmand" }
    if text.localizedCaseInsensitiveContains("selected") { return "Michelin Selected" }
    return nil
  }
  private func dateLabel(_ v: JournalVisit) -> String {
    var date = Date.FormatStyle(date: .complete, time: .omitted)
    var hour = Date.FormatStyle(date: .omitted, time: .shortened)
    if let zone = photoTimeZone ?? v.timeZone {
      date.timeZone = zone
      hour.timeZone = zone
    }
    return "\(v.start.formatted(date)) · \(v.start.formatted(hour)) – \(v.end.formatted(hour))"
  }
  private func calendarCard(_ v: JournalVisit) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Calendar Events at This Time", systemImage: "calendar").font(.footnote)
        .foregroundStyle(.secondary)
      if events.isEmpty, let event = v.event { eventLine(event, v.location) }
      ForEach(events, id: \.id) { event in eventLine(event.title, event.location) }
    }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
  }
  private func eventLine(_ title: String, _ location: String?) -> some View {
    VStack(alignment: .leading) {
      Text(CalendarTitleCleaner.cleanEventTitle(title)).font(.headline).foregroundStyle(.blue)
      if let location, !location.contains("http") {
        Text(location).font(.footnote).foregroundStyle(.secondary)
      }
    }
  }
  @ViewBuilder private func pendingCards(_ v: JournalVisit) -> some View {
    let options = JournalNearby.options(
      guide: v.name == nil ? guide : [], maps: v.name == nil ? maps : [], visit: v)
    let choice = selected ?? options.recommended ?? primary
    let checked = choice ?? options.places.first
    if options.places.isEmpty && primary == nil && v.name == nil {
      VStack(alignment: .leading, spacing: 10) {
        Label("No Michelin match found", systemImage: "magnifyingglass").font(.subheadline)
        Text(
          "We couldn't find a Michelin restaurant near this location. You can search for one manually."
        ).font(.subheadline).foregroundStyle(.secondary)
        Button("Search Restaurants") { search = true }.buttonStyle(.bordered)
      }
      .frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
    } else if options.places.count <= 1, let place = primary, v.name == nil {
      VStack(alignment: .leading, spacing: 7) {
        Label("Michelin Match Found", systemImage: "star.fill").font(.subheadline).foregroundStyle(
          .green)
        Text(place.name).font(.headline)
        if let label = awardLabel(place.award) {
          Text(label).font(.caption).foregroundStyle(.orange)
        }
        if !place.cuisine.isEmpty {
          Text(place.cuisine).font(.footnote).foregroundStyle(.secondary)
        }
        Button("Not this restaurant?") { search = true }.font(.footnote).frame(
          maxWidth: .infinity, alignment: .trailing)
      }.padding().palateCard()
    } else if !options.places.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Label("Nearby Restaurants", systemImage: "mappin.and.ellipse").font(.subheadline)
          .foregroundStyle(.secondary)
        ForEach(options.places) { place in
          Button {
            selected = place
          } label: {
            HStack {
              JournalPlaceRow(place: place)
              Spacer()
              Image(systemName: checked?.id == place.id ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(.blue)
            }
          }.buttonStyle(.plain)
        }
        Button("Not in the list?") { search = true }.font(.footnote).frame(
          maxWidth: .infinity, alignment: .trailing)
      }.padding().palateCard()
    }
    if options.places.isEmpty || (options.places.count == 1 && primary != nil && v.name == nil) {
      Button("Not in the list?") { search = true }.font(.footnote)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    VStack(spacing: 11) {
      Text(choice == nil ? "Is this a restaurant visit?" : "Confirm this restaurant?").font(
        .subheadline
      ).foregroundStyle(.secondary)
      HStack(spacing: 12) {
        Button {
          mutate(leave: true, event: "visit_rejected") {
            try JournalWrite.status($0, v.id, "rejected")
          }
        } label: {
          Text("Not a Visit").frame(maxWidth: .infinity)
        }.tint(.red)
        if let p = choice {
          Button {
            mutate(leave: true, event: "visit_confirmed") {
              try JournalWrite.confirm($0, visitID: v.id, date: v.start, place: p)
            }
          } label: {
            Text("Confirm").frame(maxWidth: .infinity)
          }.tint(.green)
        } else {
          Button {
            search = true
          } label: {
            Text("Find Restaurant").frame(maxWidth: .infinity)
          }.tint(.gray)
        }
      }.buttonStyle(.borderedProminent).controlSize(.large)
      Button {
        ignore = true
      } label: {
        Label("Ignore this location", systemImage: "location.slash")
      }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
    }.disabled(saving)
  }
  private func notesCard(_ v: JournalVisit) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if editingNotes {
        Label("Notes", systemImage: "note.text").font(.footnote).foregroundStyle(.orange)
        TextField("Add notes about this visit...", text: $notes, axis: .vertical).lineLimit(4...12)
          .focused($notesFocused).padding(8).background(
            .secondary.opacity(0.1), in: .rect(cornerRadius: 8))
        HStack {
          Button("Cancel") {
            notes = v.notes
            editingNotes = false
          }
          Spacer()
          Button(saving ? "Saving..." : "Save") {
            let value = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            saving = true
            Task {
              defer { saving = false }
              do {
                try await store.database.write {
                  try $0.execute(
                    "UPDATE visits SET notes=?,updatedAt=? WHERE id=?",
                    [JournalWrite.optional(value), JournalWrite.now, .text(v.id)])
                }
                notes = value
                editingNotes = false
                store.changed()
              } catch { self.error = error.localizedDescription }
            }
          }.disabled(saving || notes.trimmingCharacters(in: .whitespacesAndNewlines) == v.notes)
        }.buttonStyle(.bordered)
      } else {
        Button {
          notes = v.notes
          editingNotes = true
          notesFocused = true
        } label: {
          VStack(alignment: .leading, spacing: 7) {
            HStack {
              Label("Notes", systemImage: "note.text").foregroundStyle(.orange)
              Spacer()
              Label(v.notes.isEmpty ? "Add" : "Edit", systemImage: "pencil").foregroundStyle(
                .secondary)
            }.font(.footnote)
            if v.notes.isEmpty {
              Text("Tap to add notes about this visit...").italic().foregroundStyle(.secondary)
            } else {
              Text(v.notes)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain)
      }
    }.padding().palateCard()
  }
  private func labelCard(_ title: String, _ icon: String, _ values: [String], _ tint: Color)
    -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: icon).font(.footnote).foregroundStyle(tint)
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading
      ) {
        ForEach(values, id: \.self) {
          Text($0).font(.caption).padding(5).background(tint.opacity(0.14), in: .capsule)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
  }
}
