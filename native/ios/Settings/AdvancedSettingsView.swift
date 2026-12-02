import SwiftUI

struct AdvancedSettingsView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @AppStorage("hideUndoBar") private var hideUndo = false
  @AppStorage("fastAnimations") private var fast = false
  @State private var reset = false
  @State private var recompute = false
  @State private var busy = false
  @State private var message: String?
  @State private var hasConfirmed = false
  @State private var duplicates: [SettingsMergeCard.Batch] = []
  @State private var ignored: [Location] = []
  @State private var removing: Location?
  private struct Location: Identifiable, Sendable { let id, name, detail: String }

  var body: some View {
    SettingsUI.Page {
      SettingsUI.Card {
        SettingsUI.Row(
          title: "Advanced Settings", detail: "Tuning, troubleshooting, and maintenance tools",
          symbol: "slider.horizontal.3", color: SettingsUI.purple)
        VStack(alignment: .leading, spacing: 6) {
          Label("Most people can leave these settings as-is.", systemImage: "info.circle")
          Label(
            "Use them when you need more control or want to fix scanning/matching issues.",
            systemImage: "gearshape.2")
        }.font(.caption).foregroundStyle(.secondary).padding(12).frame(
          maxWidth: .infinity, alignment: .leading
        )
        .background(SettingsUI.background, in: .rect(cornerRadius: 12))
      }
      SettingsUI.Section("Interface") {
        preference(
          "Show Undo Banner", detail: "Let you undo review actions after each change",
          symbol: "arrow.uturn.backward.circle.fill", tint: .teal,
          value: hideUndo ? "Hidden" : "Shown",
          statusColor: hideUndo ? .red : .green
        ) { hideUndo.toggle() }
        preference(
          "Fast Animations", detail: "Speeds up animations for testing and power use",
          symbol: "bolt.fill", tint: SettingsUI.amber, value: fast ? "On" : "Off",
          statusColor: fast ? .green : .gray
        ) { fast.toggle() }
      }
      SettingsUI.Section("Scanning") {
        SettingsUI.Destination(
          title: "Rescan Photos",
          detail: "Run a quick rescan or deep scan to find new restaurant photos",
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
          SettingsUI.Action(
            title: "Recompute Suggestions", symbol: "arrow.triangle.2.circlepath",
            color: SettingsUI.violet
          ) { recompute = true }
          Label("Uses current Michelin data to find nearby restaurants", systemImage: "info.circle")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if !duplicates.isEmpty { SettingsMergeCard(batches: duplicates) }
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
                      removing = row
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
            reset = true
          }.disabled(scan.isWorking || store.dataOperations > 0)
          if scan.isWorking || store.dataOperations > 0 {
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
          let any = try !db.rows("SELECT 1 FROM visits WHERE status='confirmed' LIMIT 1").isEmpty
          let rows = try db.rows(
            "SELECT id,name,latitude,longitude,radius FROM ignored_locations ORDER BY createdAt DESC"
          )
          return (
            any, try SettingsMergeCard.groups(db),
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
    .alert("Reset Everything?", isPresented: $reset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset Everything", role: .destructive) {
        guard !scan.isWorking else { return }
        run(isReset: true) {
          try await scan.resetJournal(store: store)
          return "Journal reset."
        }
      }
    } message: {
      Text(
        "This removes all scans, visits, restaurant matches, and settings. Your photo library is preserved. This cannot be undone."
      )
    }
    .alert("Recompute Suggestions", isPresented: $recompute) {
      Button("Cancel", role: .cancel) {}
      Button("Recompute") {
        run {
          let count = try await PhotoVisitGrouper.recomputeSuggestions(store: store)
          return "Updated suggestions for \(count) visits."
        }
      }
    } message: {
      Text(
        "Rebuild nearby restaurant suggestions for all pending visits using the current Michelin guide?"
      )
    }
    .alert(
      "Remove Ignored Location",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { item in
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) {
        run {
          try await store.database.write {
            try $0.execute("DELETE FROM ignored_locations WHERE id=?", [.text(item.id)])
          }
          store.changed()
          return "Location removed from ignored list"
        }
      }
    } message: { item in
      Text("Stop ignoring \(item.name)? Existing rejected visits won’t be restored automatically.")
    }
    .alert(
      "Advanced Settings",
      isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(message ?? "")
    }
  }

  private func preference(
    _ title: String, detail: String, symbol: String, tint: Color,
    value: String, statusColor: Color, toggle: @escaping () -> Void
  ) -> some View {
    Button(action: toggle) {
      SettingsUI.Card {
        HStack {
          SettingsUI.Row(title: title, detail: detail, symbol: symbol, color: tint)
          Text(value).font(.caption2.weight(.semibold)).foregroundStyle(statusColor)
            .padding(.horizontal, 8).padding(.vertical, 4).background(
              statusColor.opacity(0.15), in: .capsule)
        }.contentShape(.rect)
      }
    }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value).accessibilityHint(
      detail)
  }

  private func run(isReset: Bool = false, _ action: @escaping @MainActor () async throws -> String)
  {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        message = isReset ? try await action() : try await store.withDataOperation(action)
      } catch { message = error.localizedDescription }
    }
  }
}
