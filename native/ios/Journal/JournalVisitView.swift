import MapKit
import SwiftUI

struct JournalVisitView: View, Hashable {
  enum Photo: Hashable { case asset(String), index(Int) }
  let id: String
  let photo: Photo?

  init(id: String, initialPhotoIndex: Int? = nil) {
    self.id = id
    photo = initialPhotoIndex.map(Photo.index)
  }

  init(id: String, initialAssetID: String?) {
    self.id = id
    photo = initialAssetID.map(Photo.asset)
  }

  var body: some View { JournalVisitContent(id: id, initialPhoto: photo).id(self) }
}

private struct JournalVisitContent: View {
  private enum Load {
    case loading, failed, missing
    case ready(JournalVisitDetails, revision: Int)
  }
  private enum Sheet: Identifiable {
    case search, merge
    var id: Self { self }
  }
  private struct GalleryPhoto: Identifiable { let id: String }
  private struct Draft {
    let original: String
    var text: String
  }
  private static let locationNames: NSCache<NSString, NSString> = {
    let cache = NSCache<NSString, NSString>()
    cache.countLimit = 512
    return cache
  }()

  let id: String
  @State var initialPhoto: JournalVisitView.Photo?
  private var editor = JournalEditor()
  @State private var state = Load.loading
  @State private var gallery: GalleryPhoto?
  @State private var selectedID: String?
  @State private var labelDetails = false
  @State private var showAllLabels = false
  @State private var events: [CalendarMatchingEvent] = []
  @State private var labels = (food: [String](), other: [String]())
  @State private var draft: Draft?
  @State private var sheet: Sheet?
  @State private var ignore = false
  @State private var locality: String?
  @FocusState private var notesFocused: Bool
  @Environment(JournalToastCenter.self) private var feedback

  var body: some View {
    ScrollView {
      switch state {
      case .loading: ProgressView().padding()
      case .failed: Button("Retry loading visit") { Task { await load() } }.buttonStyle(.bordered)
      case .missing:
        ContentUnavailableView {
          Label("Visit Not Found", systemImage: "fork.knife")
        } description: {
          Text("This visit doesn't exist or has been deleted.")
        } actions: {
          Button("Go Back") { editor.dismiss() }
        }
      case .ready(let details, let revision):
        content(details).task(id: revision) { await nearby(details, revision: revision) }
      }
    }.scrollDismissesKeyboard(.interactively).navigationTitle("Visit Details")
      .navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
      .task(id: editor.store.revision) { await load() }
      .task {
        PalateReporting.event(.screen("visit"))
        PalateReporting.event(.visitViewed)
      }
      .modifier(editor.alert)
  }

  private func content(_ details: JournalVisitDetails) -> some View {
    let v = details.visit
    return VStack(alignment: .leading, spacing: 18) {
      header(details).task(id: [v.latitude, v.longitude]) { await locate(v) }
      if v.status == .pending {
        pendingCards(details).task(id: [v.start, v.end]) { await calendar(v) }
      }
      JournalVisitPhotos(visit: v, ids: details.ids, videos: details.videos, feedback: { feedback.show($0) }) {
        gallery = GalleryPhoto(id: $0)
      }
      notesCard(v)
      if v.status != .pending {
        HStack(spacing: 20) {
          Button("Reset to Pending", systemImage: "arrow.clockwise") {
            editor.update { try JournalWrite.reset($0, visit: v) } then: {
              feedback.show("Visit returned to review")
            }
          }
          Button("Merge Visits", systemImage: "arrow.triangle.merge") { sheet = .merge }
        }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
          .disabled(editor.saving).frame(maxWidth: .infinity)
      }
      if details.unscanned > 0 || details.hasLabels { advanced(details) }
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .fullScreenCover(item: $gallery) { PhotoGalleryView(assetIDs: details.ids, initialID: $0.id) }
      .sheet(item: $sheet) { action in
        switch action {
        case .merge: JournalMergeView(visit: v)
        case .search:
          JournalPlacePicker(
            latitude: v.latitude, longitude: v.longitude, calendarTitle: v.event, suggested: details.guide
          ) { place in
            sheet = nil
            confirm(v, at: place)
          }
        }
      }
      .confirmationDialog("Ignore visits within 100 meters?", isPresented: $ignore, titleVisibility: .visible) {
        Button("Ignore location", role: .destructive) { editor.save { try JournalWrite.ignore($0, visit: v) } }
      } message: { Text("Palate will skip pending and future visits at this location.") }
  }

  private func confirm(_ visit: JournalVisit, at place: JournalPlace) {
    editor.save(event: .visitConfirmed) {
      try JournalWrite.confirm($0, visitID: visit.id, date: visit.start, place: place)
    }
  }

  private func load() async {
    let revision = editor.store.revision
    if case .ready(_, revision) = state { return }
    do {
      let details = try await editor.store.database.read { [id] in try JournalVisitDetails.load($0, id: id) }
      guard !Task.isCancelled, revision == editor.store.revision else { return }
      guard let details else {
        state = .missing
        return
      }
      state = .ready(details, revision: revision)
      switch initialPhoto {
      case .asset(let id) where details.ids.contains(id): gallery = GalleryPhoto(id: id)
      case .index(let i) where details.ids.indices.contains(i): gallery = GalleryPhoto(id: details.ids[i])
      default: return
      }
      initialPhoto = nil
    } catch {
      guard !Task.isCancelled, revision == editor.store.revision else { return }
      editor.error = error.localizedDescription
      if case .ready = state { return }
      state = .failed
    }
  }

  private func nearby(_ details: JournalVisitDetails, revision: Int) async {
    let visit = details.visit
    guard visit.status == .pending, visit.restaurantID == nil,
      let maps = try? await JournalNearby.shared.places(latitude: visit.latitude, longitude: visit.longitude),
      !maps.isEmpty, !Task.isCancelled else { return }
    let ranked = await details.includingNearby(maps)
    if !Task.isCancelled, revision == editor.store.revision { state = .ready(ranked, revision: revision) }
  }

  private func locate(_ visit: JournalVisit) async {
    locality = nil
    guard visit.name == nil, visit.suggestion == nil, visit.event == nil,
      CLLocationCoordinate2DIsValid(.init(latitude: visit.latitude, longitude: visit.longitude)) else { return }
    let key = "\(Locale.current.identifier)/\(visit.latitude)/\(visit.longitude)" as NSString
    if let cached = Self.locationNames.object(forKey: key) {
      locality = cached as String
      return
    }
    let location = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
    if let name = await JournalNearby.locality(location), !Task.isCancelled {
      Self.locationNames.setObject(name as NSString, forKey: key)
      locality = name
    }
  }

  private func calendar(_ visit: JournalVisit) async {
    events = []
    guard PalateCalendar.authorized else { return }
    let candidates = await PalateCalendar.shared.records(
      start: visit.start.timeIntervalSince1970 * 1000 - 1_800_000,
      end: visit.end.timeIntervalSince1970 * 1000 + 1_800_000)
    guard !Task.isCancelled else { return }
    var seen = Set<String>()
    events = candidates.filter { seen.insert(CalendarTitleCleaner.cleanEventTitle($0.title).lowercased()).inserted }
  }

  private func header(_ details: JournalVisitDetails) -> some View {
    let v = details.visit
    let name = Text(v.name ?? v.suggestion ?? v.eventTitle ?? locality ?? "Unknown Location")
      .font(.largeTitle.bold()).multilineTextAlignment(.leading)
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        badge(v.status.rawValue.capitalized, v.status.color)
        if v.food { badge("🍽️ Food", .orange) }
      }
      if let id = v.restaurantID {
        NavigationLink { JournalRestaurantView(id: id) } label: { name }.buttonStyle(.plain)
      } else {
        name
      }
      if let display = awardLabel(details.award) {
        Label(display, systemImage: JournalPlace.stars(details.award) > 0 ? "star.fill" : "fork.knife")
          .font(.subheadline).foregroundStyle(.orange)
      }
      Text(dateLabel(v, zone: details.timeZone ?? .current)).foregroundStyle(.secondary)
    }
  }

  private func badge(_ text: String, _ color: Color) -> some View {
    Text(text).font(.caption.weight(.semibold)).foregroundStyle(color).padding(.horizontal, 9)
      .padding(.vertical, 4).background(color.opacity(0.14), in: .capsule)
  }

  private func awardLabel(_ text: String) -> String? {
    let count = JournalPlace.stars(text)
    if count > 0 { return JournalStats.countLabel(count, "Michelin Star", "Michelin Stars") }
    if text.localizedCaseInsensitiveContains("bib") { return "Bib Gourmand" }
    if text.localizedCaseInsensitiveContains("selected") { return "Michelin Selected" }
    if text.localizedCaseInsensitiveContains("green star") { return "Michelin Green Star" }
    return nil
  }

  private func dateLabel(_ visit: JournalVisit, zone: TimeZone) -> String {
    let day = visit.start.formatted(Date.FormatStyle(date: .complete, time: .omitted, timeZone: zone))
    guard !visit.allDay else { return day }
    let hour = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)
    let start = day + " · " + visit.start.formatted(hour)
    return visit.start == visit.end ? start : start + " – " + visit.end.formatted(hour)
  }

  private func eventLine(_ title: String, _ location: String?) -> some View {
    VStack(alignment: .leading) {
      Text(CalendarTitleCleaner.cleanEventTitle(title)).font(.headline).foregroundStyle(.blue)
      if let location, !location.contains("http") {
        Text(location).font(.footnote).foregroundStyle(.secondary)
      }
    }
  }

  private func pendingCards(_ details: JournalVisitDetails) -> some View {
    let v = details.visit
    let choice = details.choice(selectedID: selectedID)
    let places = details.options.places
    let single = places.count <= 1 ? details.primary : nil
    return VStack(alignment: .leading, spacing: 18) {
      if !events.isEmpty || !(v.event ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Label("Calendar Events at This Time", systemImage: "calendar").font(.footnote).foregroundStyle(.secondary)
          if events.isEmpty, let event = v.event { eventLine(event, v.location) }
          ForEach(events, id: \.id) { event in eventLine(event.title, event.location) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
      }
      if v.restaurantID != nil, let primary = details.primary {
        Button("Change restaurant") { sheet = .search }.font(.footnote)
          .accessibilityLabel("Change restaurant from \(primary.name)")
      } else {
        VStack(alignment: .leading, spacing: 10) {
          if let primary = single {
            Label("Michelin Match Found", systemImage: "star.fill").font(.subheadline).foregroundStyle(.green)
            Text(primary.name).font(.headline)
            if let label = awardLabel(primary.award) { Text(label).font(.caption).foregroundStyle(.orange) }
            if !primary.cuisine.isEmpty { Text(primary.cuisine).font(.footnote).foregroundStyle(.secondary) }
          } else if places.isEmpty {
            Label("No Michelin match found", systemImage: "magnifyingglass").font(.subheadline)
            Text("We couldn't find a Michelin restaurant near this location. You can search for one manually.")
              .font(.subheadline).foregroundStyle(.secondary)
          } else {
            Label("Nearby Restaurants", systemImage: "mappin.and.ellipse").font(.subheadline).foregroundStyle(.secondary)
            ForEach(places) { place in
              Button { selectedID = place.id } label: {
                HStack {
                  JournalPlaceRow(place: place)
                  Spacer()
                  Image(systemName: choice?.id == place.id ? "checkmark.circle.fill" : "circle").foregroundStyle(.blue)
                }
              }.buttonStyle(.plain)
            }
          }
          if choice != nil {
            Button(single == nil ? "Not in the list?" : "Not this restaurant?") {
              sheet = .search
            }.font(.footnote).frame(maxWidth: .infinity, alignment: .trailing)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
      }
      VStack(spacing: 11) {
        Text(choice == nil ? "Is this a restaurant visit?" : "Confirm this restaurant?")
          .font(.subheadline).foregroundStyle(.secondary)
        HStack(spacing: 12) {
          Button {
            editor.save(event: .visitRejected) { try JournalWrite.reject($0, id: v.id) }
          } label: { Text("Not a Visit").frame(maxWidth: .infinity) }.tint(.red)
          Button {
            if let choice { confirm(v, at: choice) } else { sheet = .search }
          } label: {
            Text(choice == nil ? "Find Restaurant" : "Confirm").frame(maxWidth: .infinity)
          }.tint(choice == nil ? .gray : .green)
        }.buttonStyle(.borderedProminent).controlSize(.large)
        Button("Ignore this location", systemImage: "location.slash") { ignore = true }
          .font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
      }.disabled(editor.saving)
    }
  }

  private func notesCard(_ visit: JournalVisit) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let draft {
        let value = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // SwiftUI can read the field once more while the keyboard dismisses.
        let text = Binding(get: { self.draft?.text ?? draft.text }, set: { self.draft?.text = $0 })
        Label("Notes", systemImage: "note.text").font(.footnote).foregroundStyle(.orange)
        TextField("Add notes about this visit...", text: text, axis: .vertical).lineLimit(4...12)
          .focused($notesFocused).padding(8).background(.secondary.opacity(0.1), in: .rect(cornerRadius: 8))
        HStack {
          Button("Cancel") { self.draft = nil }
          Spacer()
          Button(editor.saving ? "Saving..." : "Save") {
            editor.update {
              try JournalWrite.saveNotes($0, visitID: visit.id, original: draft.original, value: value)
            } then: { self.draft = nil }
          }.disabled(value == draft.original)
        }.buttonStyle(.bordered)
      } else {
        Button {
          draft = Draft(original: visit.notes, text: visit.notes)
          notesFocused = true
        } label: {
          VStack(alignment: .leading, spacing: 7) {
            HStack {
              Label("Notes", systemImage: "note.text").foregroundStyle(.orange)
              Spacer()
              Label(visit.notes.isEmpty ? "Add" : "Edit", systemImage: "pencil").foregroundStyle(.secondary)
            }.font(.footnote)
            if visit.notes.isEmpty {
              Text("Tap to add notes about this visit...").italic().foregroundStyle(.secondary)
            } else {
              Text(visit.notes)
            }
          }.contentShape(.rect)
        }.buttonStyle(.plain)
      }
    }.disabled(editor.saving).padding().palateCard()
  }

  private func advanced(_ details: JournalVisitDetails) -> some View {
    DisclosureGroup("Advanced", isExpanded: $labelDetails) {
      if details.unscanned > 0 {
        VStack(alignment: .leading, spacing: 8) {
          Label("Food Detection", systemImage: "viewfinder")
          PhotoVisitAnalysisButton(visitID: id, canScan: details.canScan)
          Text("\(details.unscanned) of \(details.ids.count) photos haven't been scanned for food")
            .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
      }
      if details.visit.food && !labels.food.isEmpty {
        labelCard("Food Detected", "fork.knife", labels.food, .orange)
      }
      let other = labels.other
      if !other.isEmpty {
        Button { withAnimation { showAllLabels.toggle() } } label: {
          VStack {
            labelCard("All Image Labels (\(other.count))", "photo.stack", showAllLabels ? other : Array(other.prefix(5)), .purple)
            if !showAllLabels && other.count > 5 {
              Text("Tap to see \(other.count - 5) more labels").font(.caption).foregroundStyle(.secondary)
            }
          }
        }.buttonStyle(.plain)
      }
    }.font(.subheadline).task(id: labelDetails ? editor.store.revision : nil) {
      if labelDetails { await loadLabels() }
    }
  }

  private func labelCard(_ title: String, _ icon: String, _ values: [String], _ tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: icon).font(.footnote).foregroundStyle(tint)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading) {
        ForEach(values, id: \.self) {
          Text($0).font(.caption).padding(5).background(tint.opacity(0.14), in: .capsule)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding().palateCard()
  }

  private struct Scores {
    var order: [String] = []
    var scores: [String: Float] = [:]

    mutating func record(_ item: PhotoFoodAnalyzer.Label) {
      if scores[item.label] == nil { order.append(item.label) }
      scores[item.label] = max(scores[item.label, default: 0], item.confidence)
    }

    func formatted(excluding: Set<String> = [], limit: Int = .max) -> [String] {
      order.filter { !excluding.contains($0.lowercased()) }
        .sorted { scores[$0, default: 0] > scores[$1, default: 0] }.prefix(limit).map {
          "\($0) \(Int((min(1, scores[$0, default: 0]) * 100).rounded()))%"
        }
    }
  }

  private func loadLabels() async {
    do {
      let result = try await editor.store.database.read { [id] db in
        var food = Scores(), other = Scores()
        var foodNames = Set<String>()
        let decoder = JSONDecoder()
        func decode(_ value: String?) -> [PhotoFoodAnalyzer.Label] {
          guard let value else { return [] }
          return (try? decoder.decode([PhotoFoodAnalyzer.Label].self, from: Data(value.utf8))) ?? []
        }
        try db.forEach(
          "SELECT p.foodDetected,p.foodLabels,p.allLabels FROM photos p WHERE p.visitId=? ORDER BY \(JournalRead.photoOrder)",
          [.text(id)]
        ) { row in
          try Task.checkCancellation()
          let detected = row.int("foodDetected") == 1
          for item in decode(row.string("foodLabels")) {
            foodNames.insert(item.label.lowercased())
            if detected { food.record(item) }
          }
          for item in decode(row.string("allLabels")) { other.record(item) }
        }
        return (food.formatted(limit: 8), other.formatted(excluding: foodNames))
      }
      try Task.checkCancellation()
      labels = result
    } catch { if !Task.isCancelled { editor.error = error.localizedDescription } }
  }
}
