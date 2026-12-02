import SwiftUI

struct CalendarSettingsView: View {
  @Environment(PalateStore.self) private var store
  @State private var options: [PalateCalendar.Choice] = []
  @State private var target = ""
  @State private var counts = (create: 0, remove: 0)
  @State private var busy = false
  @State private var confirm = false
  @State private var deleting = false
  @State private var message: String?
  var body: some View {
    List {
      Section("Calendars to sync") { CalendarSelectionView() }
      Section {
        NavigationLink("Import Calendar Reservations") { CalendarImportView() }
        Button("Match Calendar Events to Visits") {
          perform {
            guard PalateCalendar.authorized else { return "Allow Calendar access first." }
            await PalateCalendar.shared.invalidate()
            try await PalateCalendar.shared.enrich(store: store)
            return "Calendar matching finished."
          }
        }
      }
      Section("Export confirmed visits") {
        Picker("Destination", selection: $target) {
          Text("Choose a calendar").tag("")
          ForEach(options.filter(\.writable)) { Text($0.title).tag($0.id) }
        }
        Button("Create \(counts.create) Calendar Events") {
          deleting = false
          confirm = true
        }.disabled(target.isEmpty || counts.create == 0)
        Button("Remove \(counts.remove) Exported Events", role: .destructive) {
          deleting = true
          confirm = true
        }.disabled(counts.remove == 0)
      }
      if busy { ProgressView() }
      if let message { Text(message).foregroundStyle(.secondary) }
    }.navigationTitle("Calendar").disabled(busy)
      .task(id: store.revision) { await refresh() }.refreshable { await refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      ) { _ in
        Task { await refresh() }
      }
      .confirmationDialog(
        deleting
          ? "Remove calendar events created by Palate?" : "Create events in the selected calendar?",
        isPresented: $confirm
      ) {
        Button(deleting ? "Remove Events" : "Create Events", role: deleting ? .destructive : nil) {
          perform {
            try await PalateCalendar.shared.export(to: deleting ? nil : target, store: store)
          }
        }
      }
  }
  private func refresh() async {
    options = await PalateCalendar.shared.choices()
    do { counts = try await PalateCalendar.shared.exportCounts(store: store) } catch {
      message = error.localizedDescription
    }
  }
  private func perform(_ action: @escaping () async throws -> String) {
    Task {
      busy = true
      defer { busy = false }
      do {
        message = try await action()
        await refresh()
      } catch { message = error.localizedDescription }
    }
  }
}
