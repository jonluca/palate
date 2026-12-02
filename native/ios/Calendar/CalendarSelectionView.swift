import EventKit
import SwiftUI

struct CalendarSelectionView: View {
  @State private var choices: [PalateCalendar.Choice] = []
  @State private var selection = UserDefaults.standard.stringArray(forKey: "selectedCalendarIds")
    .map(Set.init)
  @State private var authorized = PalateCalendar.authorized
  @State private var error: String?
  var body: some View {
    Group {
      if authorized {
        Button("Select All") { save(nil) }
        ForEach(choices) { item in
          Button {
            var ids = selection ?? Set(choices.map(\.id))
            if !ids.insert(item.id).inserted { ids.remove(item.id) }
            save(ids)
          } label: {
            HStack {
              VStack(alignment: .leading) {
                Text(item.title).foregroundStyle(.primary)
                Text(item.source).font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Image(
                systemName: selection?.contains(item.id) ?? true
                  ? "checkmark.circle.fill" : "circle")
            }
          }
          .accessibilityValue(selection?.contains(item.id) ?? true ? "Selected" : "Unselected")
        }
        if choices.isEmpty { Text("No calendars available").foregroundStyle(.secondary) }
      } else {
        Button("Allow Calendar Access") {
          Task {
            do {
              authorized = try await PalateCalendar.shared.request()
              choices = await PalateCalendar.shared.choices()
              if !authorized { error = "Enable Calendar access for Palate in Settings." }
            } catch { self.error = error.localizedDescription }
          }
        }
      }
      if let error { Text(error).foregroundStyle(.secondary) }
    }.task { await refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      ) { _ in
        Task { await refresh() }
      }
  }

  private func refresh() async {
    authorized = PalateCalendar.authorized
    choices = await PalateCalendar.shared.choices()
  }

  private func save(_ ids: Set<String>?) {
    selection = ids
    UserDefaults.standard.set(ids.map { $0.sorted() }, forKey: "selectedCalendarIds")
    Task { await PalateCalendar.shared.invalidate() }
  }
}
