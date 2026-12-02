import SwiftUI

struct OnboardingCalendars: View {
  let active: Bool
  @State private var choices = [PalateCalendar.Choice]()
  @State private var selection = UserDefaults.standard.stringArray(forKey: "selectedCalendarIds")
    .map(Set.init)
  @State private var authorized = false
  @State private var loaded = false
  private var ids: Set<String> { selection ?? Set(choices.map(\.id)) }
  private var selectedCount: Int { choices.filter { ids.contains($0.id) }.count }
  var body: some View {
    VStack(spacing: 12) {
      if !authorized || !loaded || choices.isEmpty {
        VStack(spacing: 8) {
          if authorized && !loaded {
            ProgressView()
          } else {
            Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(
              authorized ? Color.gray : .orange
            ).font(.largeTitle)
          }
          Text(
            !authorized
              ? "Grant calendar access on the previous step to select calendars"
              : loaded ? "No calendars found" : "Loading calendars..."
          )
          .foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center).font(.footnote)
        }.padding(16).frame(maxWidth: .infinity).background(
          .white.opacity(0.1), in: .rect(cornerRadius: 16))
      } else {
        HStack(spacing: 16) {
          Button("Select All") { save(Set(choices.map(\.id))) }.disabled(
            selectedCount == choices.count)
          Button("Deselect All") { save([]) }.disabled(selectedCount == 0)
        }.font(.caption).buttonStyle(.bordered).buttonBorderShape(.capsule)
        ScrollView {
          VStack(spacing: 0) {
            ForEach(choices) { choice in
              Button {
                var updated = ids
                if !updated.insert(choice.id).inserted { updated.remove(choice.id) }
                save(updated)
              } label: {
                HStack {
                  Circle().fill(Color(red: choice.red, green: choice.green, blue: choice.blue))
                    .frame(width: 10, height: 10)
                  VStack(alignment: .leading) {
                    Text(choice.title).font(.subheadline.weight(.medium))
                    Text(choice.source).font(.caption2).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Image(systemName: ids.contains(choice.id) ? "checkmark.square.fill" : "square")
                }.padding(.horizontal, 16).padding(.vertical, 10).contentShape(.rect)
              }.accessibilityValue(ids.contains(choice.id) ? "Selected" : "Unselected")
              if choice.id != choices.last?.id { Divider() }
            }
          }
        }.frame(height: min(CGFloat(choices.count) * 55, 224)).background(
          .white.opacity(0.1), in: .rect(cornerRadius: 16))
        Text(
          "\(selectedCount) of \(choices.count) calendar\(choices.count == 1 ? "" : "s") selected"
        ).font(.caption).foregroundStyle(.white.opacity(0.4))
      }
    }.task(id: active) {
      guard active else { return }
      authorized = PalateCalendar.authorized
      if authorized {
        let available = await PalateCalendar.shared.choices()
        guard !Task.isCancelled else { return }
        func normallyExcluded(_ item: PalateCalendar.Choice) -> Bool {
          let text = (item.title + " " + item.source).lowercased()
          return text.contains("holiday") || text.contains("flight")
        }
        choices = available.filter { !normallyExcluded($0) } + available.filter(normallyExcluded)
        if selection == nil && !available.isEmpty {
          save(
            Set(
              available.filter { !normallyExcluded($0) }.map(\.id)))
        }
      }
      loaded = true
    }
  }
  private func save(_ value: Set<String>?) {
    selection = value
    UserDefaults.standard.set(value.map { $0.sorted() }, forKey: "selectedCalendarIds")
    Task { await PalateCalendar.shared.invalidate() }
  }
}
