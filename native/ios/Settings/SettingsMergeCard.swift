import SwiftUI

struct SettingsMergeCard: View {
  struct Batch: Identifiable, Sendable, Equatable {
    let name: String
    var visits: [String]
    var id: String { visits[0] }
  }
  @Environment(PalateStore.self) private var store
  let batches: [Batch]
  @State private var confirmation = false
  @State private var busy = false
  @State private var notice: String?
  private var merges: Int { batches.reduce(0) { $0 + $1.visits.count - 1 } }

  var body: some View {
    Group {
      if !batches.isEmpty {
        SettingsUI.Section("Cleanup") {
          SettingsUI.Card {
            SettingsUI.Row(
              title: "Merge Duplicate Visits",
              detail: "Combine visits that occurred at the same time",
              symbol: "arrow.triangle.merge", color: .blue)
            ForEach(batches.prefix(3)) { batch in
              HStack {
                Image(systemName: "arrow.triangle.merge").foregroundStyle(.blue)
                Text(batch.name).lineLimit(1)
                Spacer()
                Text("\(batch.visits.count) visits → 1").foregroundStyle(.secondary)
              }.font(.caption).padding(8).background(
                SettingsUI.background, in: .rect(cornerRadius: 8))
            }
            if batches.count > 3 {
              Text("+\(batches.count - 3) more groups").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
              VStack(alignment: .leading) {
                Text("\(merges.formatted()) visit\(merges == 1 ? "" : "s") to merge").font(
                  .subheadline.weight(.medium))
                Text("Into \(batches.count) combined visit\(batches.count == 1 ? "" : "s")").font(
                  .caption
                ).foregroundStyle(.secondary)
              }
              Spacer()
              Button("Merge All") { confirmation = true }.buttonStyle(.bordered)
            }
          }
        }
      }
      if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
    }.disabled(busy)
      .alert("Merge Same-Restaurant Visits", isPresented: $confirmation) {
        Button("Cancel", role: .cancel) {}
        Button("Merge All") { merge() }
      } message: {
        Text(
          "Combine \(merges) duplicate visits across \(batches.count) groups? The earliest visit in each group will keep the photos."
        )
      }
  }

  nonisolated static func groups(_ db: SQLiteConnection) throws -> [Batch] {
    var result = [Batch]()
    var group: Batch?
    var lastRestaurant: String?
    var groupEnd = -Double.infinity
    try db.forEach(
      """
      SELECT v.id,v.restaurantId,r.name,v.startTime,v.endTime FROM visits v JOIN restaurants r ON r.id=v.restaurantId
      WHERE v.status='confirmed' ORDER BY v.restaurantId,v.startTime,v.id
      """
    ) { row in
      guard let id = row.string("id"), let restaurant = row.string("restaurantId"),
        let start = row.double("startTime"), let end = row.double("endTime")
      else { return }
      if restaurant != lastRestaurant || start - groupEnd > 43_200_000 {
        if let group, group.visits.count > 1 { result.append(group) }
        groupEnd = end
        group = Batch(name: row.string("name") ?? "", visits: [])
      }
      group?.visits.append(id)
      lastRestaurant = restaurant
      groupEnd = max(groupEnd, end)
    }
    if let group, group.visits.count > 1 { result.append(group) }
    return result
  }

  private func merge() {
    let approved = batches
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.withDataOperation {
          try await store.database.write { db in
            guard try Self.groups(db) == approved else {
              throw StorageError("The visits changed. Review the updated groups and try again.")
            }
            for group in approved {
              for source in group.visits.dropFirst() {
                try JournalWrite.merge(db, target: group.id, source: source)
              }
            }
          }
        }
        store.changed()
      } catch { notice = error.localizedDescription }
    }
  }
}
