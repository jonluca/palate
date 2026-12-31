import EventKit
import SwiftUI

struct CalendarSettingsView: View {
  @Environment(PalateStore.self) private var store
  @State private var authorized = PalateCalendar.authorized
  @State private var options: [PalateCalendar.Choice] = []
  @State private var selection = PalateCalendar.selectedIDs
  @State private var confirmCreate: PalateCalendar.Choice?
  @State private var confirmDelete = false
  @State private var counts = (create: 0, remove: 0)
  @State private var busy = false
  @State private var message: String?

  var body: some View {
    SettingsUI.Card {
      if authorized {
        DisclosureGroup {
          VStack(alignment: .leading, spacing: 16) {
            sources
            NavigationLink {
              CalendarImportView()
            } label: {
              SettingsUI.Row(
                title: "Import Reservations", detail: "Match calendar events with visits",
                symbol: "calendar.badge.checkmark", color: .green, disclosure: "chevron.right")
            }.buttonStyle(.plain)
            if counts.create > 0 { exportMenu }
            if counts.remove > 0 {
              Text("\(JournalStats.countLabel(counts.remove, "event", "events")) created by this app")
              SettingsUI.Action(title: "Delete All", symbol: "trash", color: .red, prominent: true) {
                confirmDelete = true
              }
            }
          }.padding(.top, 12)
        } label: {
          SettingsUI.Row(
            title: "Calendar Integration", detail: "Import reservations and export visits",
            symbol: "calendar", color: .blue)
        }
      } else {
        CalendarAccessView { perform { _ = try await PalateCalendar.shared.request() } }
      }
      if busy { ProgressView() }
      if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
    }.disabled(busy)
      .task(id: store.revision) { await refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      ) { _ in Task { await refresh() } }
      .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        Task { await refresh() }
      }
      .alert("Create Calendar Events", isPresented: $confirmCreate.isPresent(), presenting: confirmCreate) { calendar in
        Button("Cancel", role: .cancel) {}
        Button("Create Events") { export(.create(calendarID: calendar.id)) }
      } message: { calendar in
        Text("Create \(counts.create) events in \(calendar.title)?")
      }
      .alert("Delete Exported Events", isPresented: $confirmDelete) {
        Button("Cancel", role: .cancel) {}
        Button("Delete All", role: .destructive) { export(.remove) }
      } message: {
        Text("Delete the \(counts.remove) calendar events created by this app?")
      }
  }

  private func export(_ action: PalateCalendar.ExportAction) {
    perform { message = try await PalateCalendar.shared.export(action, store: store) }
  }

  private var sources: some View {
    DisclosureGroup {
      if options.isEmpty {
        Text("No calendars found").font(.footnote)
      } else {
        Button("All Calendars") {
          selection = nil
          PalateCalendar.selectedIDs = nil
        }.disabled(selection == nil)
        CalendarSources(choices: options, selection: $selection)
      }
    } label: {
      let detail = selection.map { ids in "\(options.count { ids.contains($0.id) }) of \(options.count) selected" }
      SettingsUI.Row(title: "Calendar Sources", detail: detail ?? "All Calendars", symbol: "list.bullet", color: .blue)
    }
  }

  @ViewBuilder private var exportMenu: some View {
    let writable = options.filter(\.writable)
    SettingsUI.Row(
      title: "Export to Calendar", detail: JournalStats.visitCount(counts.create) + " without events",
      symbol: "calendar.badge.plus", color: SettingsUI.violet)
    if writable.isEmpty {
      Text("No writable calendars found").font(.footnote)
    } else {
      Menu("Choose Calendar", systemImage: "calendar.badge.plus") {
        ForEach(writable) { calendar in
          Button { confirmCreate = calendar } label: {
            Text(calendar.title)
            Text(calendar.source + (calendar.primary ? " • Primary" : ""))
          }
        }
      }.buttonStyle(.bordered)
    }
  }

  private func refresh() async {
    authorized = PalateCalendar.authorized
    guard authorized else {
      options = []
      confirmCreate = nil
      confirmDelete = false
      counts = (0, 0)
      return
    }
    let choices = await PalateCalendar.shared.choices()
    guard !Task.isCancelled, PalateCalendar.authorized else { return }
    options = choices
    selection = PalateCalendar.selectedIDs
    confirmCreate = choices.first { $0.id == confirmCreate?.id && $0.writable }
    do {
      let refreshed = try await PalateCalendar.shared.exportCounts(store: store)
      if !Task.isCancelled, PalateCalendar.authorized { counts = refreshed }
    } catch {
      if !Task.isCancelled { message = error.localizedDescription }
    }
  }
  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.withDataOperation(action)
        await refresh()
      } catch { message = error.localizedDescription }
    }
  }
}
