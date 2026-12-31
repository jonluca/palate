import SwiftUI

struct AdvancedSettingsView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @AppStorage("hideUndoBar") private var hideUndo = false
  @AppStorage("fastAnimations") private var fast = false
  private enum Action {
    case reset, recompute, remove(Location), merge([JournalRead.MergeGroup])
  }
  @State private var confirmation: Action?
  @State private var busy = false
  @State private var message: String?
  @State private var hasConfirmed = false
  @State private var duplicates: [JournalRead.MergeGroup] = []
  @State private var ignored: [Location] = []
  private struct Location: Identifiable, Sendable { let id, name, detail: String }

  var body: some View {
    let blocked = scan.isWorking || store.dataOperations > 0
    SettingsUI.Page {
      SettingsUI.Section("Interface") {
        SettingsUI.Card {
          Toggle("Show Undo Banner", isOn: Binding(get: { !hideUndo }, set: { hideUndo = !$0 }))
          Toggle("Fast Animations", isOn: $fast)
        }
      }
      SettingsUI.Section("Scanning") {
        SettingsUI.Destination(
          title: "Rescan Photos",
          detail: "Check for new photos and finish analyzing any remaining photos",
          symbol: "arrow.triangle.2.circlepath", color: .blue
        ) { PhotoScanView() }
        .disabled(scan.isWorking)
      }
      SettingsUI.Section("Matching") {
        SettingsUI.Card {
          SettingsUI.Row(
            title: "Refresh Suggestions",
            detail: "Rebuild nearby restaurant matches for pending visits",
            symbol: "arrow.triangle.2.circlepath", color: SettingsUI.violet)
          Button("Recompute Suggestions") { confirmation = .recompute }.buttonStyle(.bordered)
          Text("Uses the current Michelin guide.").font(.caption).foregroundStyle(.secondary)
        }
      }
      if !duplicates.isEmpty {
        SettingsUI.Section("Cleanup") {
          SettingsUI.Card {
            SettingsUI.Row(
              title: "Merge Duplicate Visits", detail: "Group visits to the same restaurant up to 12 hours apart",
              symbol: "arrow.triangle.merge", color: .blue)
            ForEach(duplicates.prefix(3)) { group in
              LabeledContent(group.name, value: "\(group.sources.count + 1) visits → 1").font(.caption)
            }
            if duplicates.count > 3 { Text("+\(duplicates.count - 3) more groups").font(.caption) }
            Button("Merge All") { confirmation = .merge(duplicates) }.buttonStyle(.bordered)
          }
        }
      }
      SettingsUI.Section("Detection & Matching") {
        PhotoKeywordsView()
        SettingsGoogleKey()
      }
      if !ignored.isEmpty {
        SettingsUI.Section("Ignored Locations") {
          SettingsUI.Card {
            SettingsUI.Row(
              title: "\(ignored.count) Location\(ignored.count == 1 ? "" : "s") Ignored",
              detail: "Visits at these locations are automatically skipped",
              symbol: "location.slash", color: .gray)
            ScrollView {
              LazyVStack {
                ForEach(ignored) { row in
                  HStack {
                    VStack(alignment: .leading) {
                      Text(row.name).font(.subheadline.weight(.medium))
                      Text(row.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                      confirmation = .remove(row)
                    } label: {
                      Image(systemName: "xmark.circle.fill").padding(8)
                    }
                    .accessibilityLabel("Remove \(row.name)")
                  }.padding(8).background(SettingsUI.background, in: .rect(cornerRadius: 12))
                }
              }
            }.frame(height: min(200, CGFloat(ignored.count) * 65))
          }
        }
      }
      if hasConfirmed { SettingsUI.Section("Backup") { JournalExportView() } }
      SettingsUI.Section("Danger Zone") {
        SettingsUI.Card {
          SettingsUI.Row(
            title: "Reset App Data", detail: "Delete scans, visits, and restaurant matches",
            symbol: "trash", color: .red)
          SettingsUI.Action(title: "Reset Everything", color: .red, prominent: true) {
            confirmation = .reset
          }.disabled(blocked)
          if blocked {
            Text("Finish the current scan or data operation before resetting.").font(.caption)
          }
        }
      }
      if busy { ProgressView() }
    }.navigationTitle("Advanced Settings").navigationBarTitleDisplayMode(.inline).toolbar(
      .hidden, for: .tabBar
    )
    .disabled(busy)
    .task(id: store.revision) {
      do {
        (hasConfirmed, duplicates, ignored) = try await store.database.read { db in
          let any = try db.hasRow("SELECT 1 FROM visits WHERE status='confirmed'")
          let rows = try db.rows(
            "SELECT id,name,latitude,longitude,radius FROM ignored_locations ORDER BY createdAt DESC"
          )
          return (
            any, try JournalRead.duplicateVisits(db),
            rows.compactMap { row -> Location? in
              guard let id = row.string("id") else { return nil }
              let detail = String(
                format: "%.4f, %.4f • %dm radius", row.double("latitude") ?? 0,
                row.double("longitude") ?? 0, row.int("radius") ?? 0)
              return Location(
                id: id, name: row.string("name") ?? "Unnamed Location", detail: detail)
            }
          )
        }
      } catch { message = error.localizedDescription }
    }
    .alert("Advanced Settings", isPresented: $confirmation.isPresent(), presenting: confirmation) { action in
      Button("Cancel", role: .cancel) {}
      switch action {
      case .reset: Button("Reset Everything", role: .destructive) { run(action) }
      case .remove: Button("Remove", role: .destructive) { run(action) }
      case .merge: Button("Merge All") { run(action) }
      case .recompute: Button("Recompute") { run(action) }
      }
    } message: { action in
      switch action {
      case .reset:
        Text("Delete all scans, visits, restaurant matches and settings? Your photo library is preserved. This cannot be undone.")
      case .remove(let item):
        Text("Stop ignoring \(item.name)? Existing rejected visits won’t be restored automatically.")
      case .merge(let groups):
        let count = groups.reduce(0) { $0 + $1.sources.count }
        Text("Merge \(count) duplicate visits across \(groups.count) groups? The earliest visit in each group will keep the photos.")
      case .recompute:
        Text("Rebuild suggestions for all pending visits using the current Michelin guide?")
      }
    }
    .modifier(JournalErrorModifier(message: $message))
  }

  private func run(_ action: Action) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        switch action {
        case .reset:
          try await scan.resetJournal(store: store)
          message = "Journal reset."
        case .recompute:
          let count = try await store.withDataOperation { try await store.database.recomputeSuggestions() }
          store.changed()
          message = "Updated suggestions for \(count) visits."
        case .remove(let item):
          try await store.withDataOperation {
            try await store.database.write {
              try $0.execute("DELETE FROM ignored_locations WHERE id=?", [.text(item.id)])
            }
          }
          store.changed()
          message = "Location removed from ignored list"
        case .merge(let approved):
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
        }
      } catch { message = error.localizedDescription }
    }
  }
}
