import SwiftUI

struct CalendarSources: View {
  let choices: [PalateCalendar.Choice]
  @Binding var selection: Set<String>?

  var body: some View {
    ForEach(choices) { calendar in
      Toggle(isOn: Binding(
        get: { selection?.contains(calendar.id) ?? true },
        set: { enabled in
          var ids = selection ?? Set(choices.map(\.id))
          if enabled { ids.insert(calendar.id) } else { ids.remove(calendar.id) }
          selection = ids
          PalateCalendar.selectedIDs = ids
        }
      )) {
        HStack {
          Circle().fill(Color(red: calendar.red, green: calendar.green, blue: calendar.blue))
            .frame(width: 12, height: 12)
          VStack(alignment: .leading) {
            Text(calendar.title).font(.subheadline)
            Text(calendar.source).font(.caption).foregroundStyle(.secondary)
          }
        }
      }.padding(.vertical, 5)
    }
  }
}
