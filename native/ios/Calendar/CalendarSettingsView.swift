import EventKit
import SwiftUI

struct CalendarSettingsView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.openURL) private var openURL
  @State private var authorized = PalateCalendar.authorized
  @State private var expanded = false
  @State private var sources = false
  @State private var options: [PalateCalendar.Choice] = []
  @State private var selection = UserDefaults.standard.stringArray(forKey: "selectedCalendarIds")
    .map(Set.init)
  @State private var target: PalateCalendar.Choice?
  @State private var picker = false
  @State private var confirmCreate = false
  @State private var confirmDelete = false
  @State private var counts = (create: 0, remove: 0)
  @State private var busy = false
  @State private var message: String?

  var body: some View {
    SettingsUI.Card {
      if authorized {
        Button {
          expanded.toggle()
        } label: {
          SettingsUI.Row(
            title: "Calendar Integration", detail: "Import reservations and export visits",
            symbol: "calendar", color: .blue, disclosure: expanded ? "chevron.up" : "chevron.down")
        }.buttonStyle(.plain)
        if expanded {
          VStack(alignment: .leading, spacing: 12) {
            Button {
              sources.toggle()
            } label: {
              SettingsUI.Row(
                title: "Calendar Sources",
                detail: selection.map { "\($0.count) of \(options.count) selected" }
                  ?? "All \(options.count) calendar\(options.count == 1 ? "" : "s")",
                symbol: "list.bullet", color: .blue,
                disclosure: sources ? "chevron.up" : "chevron.down")
            }.buttonStyle(.plain)
            if sources {
              if options.count > 1 {
                Button {
                  save(nil)
                } label: {
                  HStack {
                    Image(systemName: selection == nil ? "checkmark.circle.fill" : "circle")
                    Text("All Calendars")
                    Spacer()
                    if selection == nil { Text("Active").font(.caption) }
                  }
                }.buttonStyle(.plain)
              }
              ForEach(options) { item in
                Button {
                  var ids = selection ?? Set(options.map(\.id))
                  if !ids.insert(item.id).inserted { ids.remove(item.id) }
                  save(ids)
                } label: {
                  optionRow(item, checked: selection?.contains(item.id) ?? true)
                }
                .buttonStyle(.plain).accessibilityValue(
                  selection?.contains(item.id) ?? true ? "Selected" : "Unselected")
              }
              if options.isEmpty { Text("No calendars found").font(.footnote) }
            }
            NavigationLink {
              CalendarImportView()
            } label: {
              SettingsUI.Row(
                title: "Import Reservations", detail: "Match calendar events with visits",
                symbol: "calendar.badge.checkmark", color: .green, disclosure: "chevron.right")
            }.buttonStyle(.plain)
            if counts.create > 0 {
              SettingsUI.Row(
                title: "Export to Calendar",
                detail:
                  "\(counts.create.formatted()) visit\(counts.create == 1 ? "" : "s") without events",
                symbol: "calendar.badge.plus", color: SettingsUI.violet)
              SettingsUI.Action(
                title: "Choose Calendar", symbol: "calendar.badge.plus", color: SettingsUI.violet
              ) { picker = true }
            }
            if counts.remove > 0 {
              SettingsUI.Row(
                title: "Exported Events",
                detail:
                  "\(counts.remove.formatted()) event\(counts.remove == 1 ? "" : "s") created by this app",
                symbol: "calendar.badge.minus", color: .red)
              SettingsUI.Action(title: "Delete All", symbol: "trash", color: .red, prominent: true)
              { confirmDelete = true }
            }
            Label(
              "Calendar events help match reservations with photo visits",
              systemImage: "info.circle"
            ).font(.caption).foregroundStyle(.secondary)
          }
        }
      } else {
        SettingsUI.Row(
          title: "Calendar Integration", detail: "Grant access to sync and export calendar events",
          symbol: "calendar", color: .blue)
        SettingsUI.Action(title: "Grant Calendar Access", symbol: "calendar") {
          let status = EKEventStore.authorizationStatus(for: .event)
          if status == .denied || status == .restricted {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
          } else {
            perform { _ = try await PalateCalendar.shared.request() }
          }
        }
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
      .sheet(
        isPresented: $picker,
        onDismiss: {
          if confirmAfterPicking {
            confirmAfterPicking = false
            confirmCreate = true
          }
        }
      ) {
        NavigationStack {
          List {
            Text(
              "Select which calendar to add \(counts.create.formatted()) event\(counts.create == 1 ? "" : "s") to"
            )
            ForEach(options.filter(\.writable)) { item in
              Button {
                target = item
              } label: {
                optionRow(item, checked: target?.id == item.id)
              }.buttonStyle(.plain)
            }
            if !options.contains(where: \.writable) {
              ContentUnavailableView(
                "No writable calendars found", systemImage: "calendar.badge.exclamationmark",
                description: Text("Make sure you have calendar access enabled"))
            }
          }.navigationTitle("Select Calendar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picker = false } }
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                  confirmAfterPicking = true
                  picker = false
                }.disabled(target == nil)
              }
            }
        }
      }
      .alert("Create Calendar Events", isPresented: $confirmCreate) {
        Button("Cancel", role: .cancel) {}
        Button("Create Events") {
          guard let id = target?.id else { return }
          perform { message = try await PalateCalendar.shared.export(to: id, store: store) }
        }
      } message: {
        Text("Create \(counts.create) events in \(target?.title ?? "the selected calendar")?")
      }
      .alert("Delete Exported Events", isPresented: $confirmDelete) {
        Button("Cancel", role: .cancel) {}
        Button("Delete All", role: .destructive) {
          perform { message = try await PalateCalendar.shared.export(to: nil, store: store) }
        }
      } message: {
        Text("Delete the \(counts.remove) calendar events created by this app?")
      }
  }

  @State private var confirmAfterPicking = false

  private func optionRow(_ item: PalateCalendar.Choice, checked: Bool) -> some View {
    HStack(spacing: 12) {
      Circle().fill(Color(red: item.red, green: item.green, blue: item.blue)).frame(
        width: 16, height: 16)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.title).font(.subheadline)
        Text(item.source + (item.primary && picker ? " • Primary" : "")).font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Image(systemName: checked ? "checkmark.circle.fill" : "circle").foregroundStyle(
        checked ? .blue : .gray)
    }.padding(.vertical, 5).contentShape(.rect)
  }

  private func save(_ ids: Set<String>?) {
    selection = ids
    UserDefaults.standard.set(ids.map { $0.sorted() }, forKey: "selectedCalendarIds")
    Task { await PalateCalendar.shared.invalidate() }
  }

  private func refresh() async {
    authorized = PalateCalendar.authorized
    guard authorized else { return }
    options = await PalateCalendar.shared.choices()
    selection = UserDefaults.standard.stringArray(forKey: "selectedCalendarIds").map(Set.init)
    if let target, !options.contains(where: { $0.id == target.id && $0.writable }) {
      self.target = nil
    }
    do { counts = try await PalateCalendar.shared.exportCounts(store: store) } catch {
      message = error.localizedDescription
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
