import SwiftUI

struct JournalReviewView: View {
  @Environment(PalateStore.self) private var store
  @AppStorage("reviewFoodFilter") private var food = "on"
  @AppStorage("reviewRestaurantMatchesFilter") private var match = "on"
  @AppStorage("reviewFiltersCollapsed") private var collapsed = true
  @AppStorage("hideUndoBar") private var hideUndo = false
  @State private var manifest: JournalReviewManifest?
  @State private var visits: [JournalVisit] = []
  @State private var keys: [JournalReviewManifest.Entry] = []
  @State private var exact: [String: JournalPlace] = [:]
  @State private var ahead = JournalPreviewWindow()
  @State private var eligibleMaps = Set<String>()
  private var exactCount: Int { exact.count }
  @State private var generation = -1
  @State private var approve = false
  @State private var pending = false
  @State private var undo: JournalVisit?
  @State private var suggestions = [String: [JournalPlace]]()
  @State private var displayedRequest = [String]()
  @State private var undoTimestamp: Int?
  @State private var error: String?
  private var request: [String] { [String(store.revision), food, match] }

  var body: some View {
    List {
      if let manifest {
        Section {
          if manifest.entries.isEmpty {
            Text("No visits pending review").foregroundStyle(.secondary)
          } else {
            Text(
              exactCount > 0
                ? "\(exactCount) exact matches · \(keys.count-exactCount) manual reviews"
                : "\(keys.count) visits need manual review"
            )
            .font(.subheadline).foregroundStyle(.secondary)
            DisclosureGroup(
              "Filters", isExpanded: Binding(get: { !collapsed }, set: { collapsed = !$0 })
            ) {
              Toggle(
                "Food", isOn: Binding(get: { food == "on" }, set: { food = $0 ? "on" : "off" }))
              Toggle(
                "Restaurant match",
                isOn: Binding(get: { match == "on" }, set: { match = $0 ? "on" : "off" }))
            }
          }
          if exactCount > 1 {
            Button("Approve all exact matches (\(exactCount))") { approve = true }.disabled(pending)
          }
        }
      }
      Section {
        ForEach(JournalIndexedRows(values: visits)) { item in
          let visit = item.value
          JournalReviewCard(
            visit: visit, guide: suggestions[visit.id] ?? [], exact: exact[visit.id],
            searchMaps: eligibleMaps.contains(visit.id), busy: pending,
            visible: { size in
              ahead = JournalPreviewWindow(
                rows: visits, after: item.index, count: visit.preview.count, size: size,
                preview: \.preview)
            }
          ) { confirm, place in
            update(visit, confirm: confirm, place: place)
          }.modifier(JournalCardSurface())
        }
        if visits.count < keys.count {
          ProgressView().task(id: visits.last?.id) { await load(append: true) }
        } else if let manifest, visits.isEmpty {
          if manifest.entries.isEmpty {
            ContentUnavailableView(
              "Review complete", systemImage: "checkmark.circle",
              description: Text("No more visits to review right now."))
            NavigationLink("Scan for new photos") { PhotoScanView() }
          } else {
            ContentUnavailableView(
              "No visits match these filters", systemImage: "line.3.horizontal.decrease.circle")
            Button("Clear filters") {
              food = "off"
              match = "off"
            }
          }
        } else if manifest == nil {
          ProgressView()
        }
      }
      Section { NavigationLink("Review calendar events") { CalendarImportView() } }
    }
    .modifier(
      PhotoPreheatWindow(assetIDs: ahead.ids, thumbnailSize: ahead.size, scope: "journal.review")
    )
    .navigationTitle("Review Visits").navigationBarTitleDisplayMode(.large)
    .toolbar {
      NavigationLink {
        JournalQuickActionsView()
      } label: {
        Label("Quick actions", systemImage: "bolt")
      }
    }
    .safeAreaInset(edge: .bottom) {
      if let undo, !hideUndo {
        HStack {
          Text("Visit updated")
          Spacer()
          Button("Undo") { restore(undo) }
        }.padding().background(.regularMaterial)
      }
    }
    .task(id: request) { await load(append: false) }
    .refreshable {
      generation = -1
      displayedRequest = []
      await load(append: false)
    }
    .confirmationDialog(
      "Approve all exact matches?", isPresented: $approve, titleVisibility: .visible
    ) {
      Button("Approve \(exactCount) visits") {
        let records = manifest?.exact ?? []
        run(removing: Set(records.map(\.id))) {
          try JournalReviewManifest.approve($0, records: records)
        }
      }
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func update(_ v: JournalVisit, confirm: Bool, place: JournalPlace?) {
    run(undoVisit: v, removing: [v.id], event: confirm ? "visit_confirmed" : "visit_rejected") {
      db in
      if confirm, let place {
        try JournalWrite.confirm(db, visitID: v.id, date: v.start, place: place)
      } else {
        try db.execute(
          "UPDATE visits SET status='rejected',updatedAt=? WHERE id=? AND status='pending'",
          [JournalWrite.now, .text(v.id)])
      }
      guard try db.rows("SELECT changes() n").first?.int("n") == 1 else {
        throw StorageError("This visit has already been reviewed.")
      }
    }
  }
  private func restore(_ v: JournalVisit) {
    guard let stamp = undoTimestamp else { return }
    run { db in
      try db.execute(
        "UPDATE visits SET status=?,restaurantId=?,awardAtVisit=?,updatedAt=? WHERE id=? AND updatedAt=?",
        [
          .text(v.status), v.restaurantID.map(SQLValue.text) ?? .null,
          v.originalAward.map(SQLValue.text) ?? .null, JournalWrite.now, .text(v.id),
          .integer(Int64(stamp)),
        ])
      guard try db.rows("SELECT changes() n").first?.int("n") == 1 else {
        throw StorageError("This visit has changed since the review action.")
      }
    }
  }
  private func run(
    undoVisit: JournalVisit? = nil, removing: Set<String> = [], event: String? = nil,
    _ body: @escaping @Sendable (SQLiteConnection) throws -> Void
  ) {
    guard !pending else { return }
    pending = true
    let previous = store.revision
    Task {
      defer { pending = false }
      do {
        undoTimestamp = try await store.database.write { db -> Int? in
          try body(db)
          guard let undoVisit else { return nil }
          return try db.rows("SELECT updatedAt FROM visits WHERE id=?", [.text(undoVisit.id)])
            .first?.int("updatedAt")
        }
        undo = undoVisit
        let canPatch =
          !removing.isEmpty && generation == previous && store.revision == previous
          && displayedRequest == request
        store.changed()
        if canPatch, let manifest {
          self.manifest = manifest.removing(removing)
          visits.removeAll { removing.contains($0.id) }
          keys.removeAll { removing.contains($0.id) }
          for id in removing {
            exact.removeValue(forKey: id)
            suggestions.removeValue(forKey: id)
          }
          eligibleMaps = Set(keys.lazy.filter { $0.matchedRestaurant == nil }.prefix(8).map(\.id))
          generation = store.revision
          displayedRequest = request
        }
        if let event { PalateReporting.event(event) }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func load(append: Bool) async {
    let (key, revision, wantFood, wantMatch) = (
      request, store.revision, food == "on", match == "on"
    )
    if !append && displayedRequest == key { return }
    do {
      let list: JournalReviewManifest
      if let manifest, generation == revision {
        list = manifest
      } else {
        list = try await store.database.read { try JournalReviewManifest.load($0) }
      }
      let ordered =
        append
        ? keys
        : list.matching(food: wantFood, restaurant: wantMatch)
      let offset = append ? visits.count : 0
      let ids = ordered.dropFirst(offset).prefix(64).map(\.id)
      let (page, places) = try await store.database.read { db in
        (
          try JournalReviewManifest.hydrate(db, ids: ids),
          try JournalReviewManifest.suggestions(db, ids: ids)
        )
      }
      try Task.checkCancellation()
      guard key == request, !append || visits.count == offset else { return }
      if !append {
        manifest = list
        keys = ordered
        visits = page
        suggestions = places
        displayedRequest = key
        if generation != revision {
          exact = Dictionary(
            uniqueKeysWithValues: list.entries.compactMap { entry in
              entry.exact.map { (entry.id, $0) }
            })
          generation = revision
        }
        eligibleMaps = Set(ordered.lazy.filter { $0.matchedRestaurant == nil }.prefix(8).map(\.id))
      } else {
        visits += page
        suggestions.merge(places) { _, new in new }
      }
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
