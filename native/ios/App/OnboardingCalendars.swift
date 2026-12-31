import SwiftUI

struct OnboardingCalendars: View {
  let active: Bool
  private enum Load { case loading, denied, available([PalateCalendar.Choice]) }
  @State private var state = Load.loading
  @State private var selection = PalateCalendar.selectedIDs

  var body: some View {
    VStack(spacing: 12) {
      switch state {
      case .loading: ProgressView("Loading calendars…")
      case .denied: Text("Grant calendar access on the previous step to select calendars")
      case .available(let choices) where choices.isEmpty: Text("No calendars found")
      case .available(let choices):
        let ids = Set(choices.map(\.id))
        let count = ids.intersection(selection ?? ids).count
        HStack(spacing: 16) {
          Button("Select All") { save(ids) }.disabled(count == ids.count)
          Button("Deselect All") { save([]) }.disabled(count == 0)
        }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        ScrollView {
          CalendarSources(choices: choices, selection: $selection).padding(.horizontal)
        }.frame(height: min(CGFloat(choices.count) * 55, 224))
          .background(.white.opacity(0.1), in: .rect(cornerRadius: 16))
        Text("\(count) of \(choices.count) selected").font(.caption).foregroundStyle(.secondary)
      }
    }.font(.footnote).task(id: active) {
      guard active else { return }
      guard PalateCalendar.authorized else {
        state = .denied
        return
      }
      let available = await PalateCalendar.shared.choices()
      guard !Task.isCancelled else { return }
      let groups = Dictionary(grouping: available) { item in
        let text = (item.title + " " + item.source).lowercased()
        return text.contains("holiday") || text.contains("flight")
      }
      let suggested = groups[false] ?? []
      state = .available(suggested + (groups[true] ?? []))
      if selection == nil && !available.isEmpty { save(Set(suggested.map(\.id))) }
    }
  }

  private func save(_ ids: Set<String>) {
    selection = ids
    PalateCalendar.selectedIDs = ids
  }
}
