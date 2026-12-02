import SwiftUI

struct AdvancedSettingsView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @AppStorage("hideUndoBar") private var hideUndo = false
  @AppStorage("fastAnimations") private var fast = false
  @AppStorage("googleMapsApiKey") private var googleKey = ""
  @State private var reset = false
  @State private var busy = false
  @State private var message: String?
  @State private var ignored: [Location] = []
  @State private var removing: Location?
  private struct Location: Identifiable, Sendable {
    let id: String, name: String
  }
  var body: some View {
    List {
      Section("Interface") {
        Toggle("Hide undo bar", isOn: $hideUndo)
        Toggle("Fast animations", isOn: $fast)
      }
      Section("Scanning") {
        NavigationLink("Rescan Photos") { PhotoScanView() }
        NavigationLink("Merge Duplicate Visits") { JournalMergeDuplicatesView() }
        Button("Recompute Restaurant Suggestions") {
          run {
            let total = try await PhotoVisitGrouper.recomputeSuggestions(store: store)
            return "Updated suggestions for \(total) visits."
          }
        }.disabled(scan.isWorking)
      }
      Section("Detection & matching") {
        NavigationLink("Food Keywords") { PhotoKeywordsView() }
        SecureField("Google Maps API key", text: $googleKey).textInputAutocapitalization(.never)
          .autocorrectionDisabled()
      }
      if !ignored.isEmpty {
        Section("Ignored locations") {
          ForEach(ignored) { row in
            HStack {
              Text(row.name)
              Spacer()
              Button("Remove") { removing = row }.foregroundStyle(.red)
            }
          }
        }
      }
      Section("Backup") { NavigationLink("Export Visits") { JournalExportView() } }
      Section("Michelin guide") {
        Button("Check for Guide Updates") {
          run {
            try await GuideUpdates.shared.refresh(store, force: true)
            return "The offline guide is up to date."
          }
        }
      }
      Section("Danger zone") {
        Button("Reset Everything", role: .destructive) { reset = true }.disabled(scan.isWorking)
      }
      if busy { ProgressView() }
      if let message { Text(message).foregroundStyle(.secondary) }
    }.navigationTitle("Advanced Settings").disabled(busy)
      .task(id: store.revision) {
        do {
          ignored = try await store.database.read { db in
            try db.rows(
              "SELECT id,name,latitude,longitude FROM ignored_locations ORDER BY createdAt DESC"
            ).compactMap { row in
              guard let id = row.string("id") else { return nil }
              let coordinates = String(
                format: "%.4f, %.4f", row.double("latitude") ?? 0, row.double("longitude") ?? 0)
              return Location(id: id, name: row.string("name") ?? coordinates)
            }
          }
        } catch { message = error.localizedDescription }
      }.confirmationDialog("Erase your journal and settings?", isPresented: $reset) {
        Button("Reset Everything", role: .destructive) {
          guard !scan.isWorking else { return }
          run {
            try await scan.resetJournal(store: store)
            return "Journal reset."
          }
        }
      } message: {
        Text("This removes visits, matches and settings. Your photo library is preserved.")
      }
      .confirmationDialog(
        "Stop ignoring this location?",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { item in
        Button("Remove", role: .destructive) {
          run {
            try await store.database.write {
              try $0.execute("DELETE FROM ignored_locations WHERE id=?", [.text(item.id)])
            }
            store.changed()
            return "Location removed."
          }
        }
      }
  }
  private func run(_ action: @escaping @MainActor () async throws -> String) {
    Task {
      busy = true
      defer { busy = false }
      do { message = try await action() } catch { message = error.localizedDescription }
    }
  }
}
