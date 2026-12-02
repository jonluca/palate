import SwiftUI

struct JournalVisitsView: View {
  @Environment(PalateStore.self) private var store
  @AppStorage("visitsFilter") private var filter = "all"
  @State private var visits: [JournalVisit] = []
  @State private var counts: [String: Int] = [:]
  @State private var more = false
  @State private var ahead = JournalPreviewWindow()
  @State private var loaded = false
  @State private var error: String?
  private var request: [String] { [filter, String(store.revision)] }

  var body: some View {
    List {
      Section {
        Picker("Show", selection: $filter) {
          ForEach(["All", "Confirmed", "Pending", "Rejected", "Food"], id: \.self) { option in
            Text("\(option) (\(counts[option.lowercased()] ?? 0))").tag(option.lowercased())
          }
        }
      }
      Section {
        ForEach(JournalIndexedRows(values: visits)) { item in
          VStack(alignment: .leading, spacing: 0) {
            JournalPhotoStrip(ids: item.value.preview, visitID: item.id) { size in
              ahead = JournalPreviewWindow(
                rows: visits, after: item.index, count: item.value.preview.count, size: size,
                preview: \.preview)
            }
            NavigationLink {
              JournalVisitView(id: item.id)
            } label: {
              JournalVisitRow(visit: item.value, showsPreview: false).contentShape(.rect)
            }.buttonStyle(.plain)
          }.modifier(JournalCardSurface())
        }
        if more { ProgressView().task(id: visits.last?.id) { await load(append: true) } }
        if visits.isEmpty && loaded {
          ContentUnavailableView(
            "No visits", systemImage: "fork.knife",
            description: Text("Scan your library or change the visit filter."))
          NavigationLink("Scan for new photos") { PhotoScanView() }
        }
      }
    }.modifier(
      PhotoPreheatWindow(assetIDs: ahead.ids, thumbnailSize: ahead.size, scope: "journal.visits")
    ).navigationTitle("All Visits")
      .task(id: request) { await load(append: false) }.refreshable { await load(append: false) }
      .modifier(JournalErrorModifier(message: $error))
  }

  private func load(append: Bool) async {
    let (key, mode, after) = (request, filter.capitalized, append ? visits.last : nil)
    do {
      let (page, stats) = try await store.database.read { db in
        var counts = [String: Int]()
        if !append {
          for row in try db.rows(
            "SELECT status,count(*) n,sum(foodProbable) food FROM visits GROUP BY status")
          {
            counts[row.string("status") ?? ""] = row.int("n") ?? 0
            counts["all", default: 0] += row.int("n") ?? 0
            counts["food", default: 0] += row.int("food") ?? 0
          }
        }
        return (try JournalRead.visits(db, filter: mode, after: after), counts)
      }
      try Task.checkCancellation()
      guard key == request, !append || visits.last?.id == after?.id else { return }
      if append {
        visits += page
      } else {
        visits = page
        counts = stats
      }
      loaded = true
      more = page.count == 64
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
