import SwiftUI

struct SettingsMergeCard: View {
  @Environment(PalateStore.self) private var store
  let batches: [JournalRead.MergeGroup]
  @State private var confirmation: [JournalRead.MergeGroup]?
  @State private var busy = false
  @State private var notice: String?

  var body: some View {
    let merges = (confirmation ?? batches).reduce(0) { $0 + $1.sources.count }
    Group {
      SettingsUI.Section("Cleanup") {
        SettingsUI.Card {
          SettingsUI.Row(
            title: "Merge Duplicate Visits",
            detail: "Group visits to the same restaurant when each gap is 12 hours or less",
            symbol: "arrow.triangle.merge", color: .blue)
          ForEach(batches.prefix(3)) { batch in
            HStack {
              Image(systemName: "arrow.triangle.merge").foregroundStyle(.blue)
              Text(batch.name).lineLimit(1)
              Spacer()
              Text("\(batch.sources.count + 1) visits → 1").foregroundStyle(.secondary)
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
            Button("Merge All") { confirmation = batches }.buttonStyle(.bordered)
          }
        }
      }
      if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
    }.disabled(busy)
      .alert(
        "Merge Same-Restaurant Visits",
        isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
        presenting: confirmation
      ) { approved in
        Button("Cancel", role: .cancel) {}
        Button("Merge All") { merge(approved) }
      } message: { approved in
        Text(
          "Merge \(merges) duplicate visits across \(approved.count) groups? The earliest visit in each group will keep the photos."
        )
      }
  }

  private func merge(_ approved: [JournalRead.MergeGroup]) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.withDataOperation {
          try await store.database.write { db in
            guard try JournalRead.duplicateVisits(db) == approved else {
              throw StorageError("The visits changed. Review the updated groups and try again.")
            }
            for group in approved {
              for source in group.sources {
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
