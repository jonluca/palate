import SwiftUI

struct JournalAddVisitView: View {
  let place: JournalPlace
  private var editor = JournalEditor()
  @State private var daysAgo: Int? = 0
  @State private var input = ""
  @State private var notes = ""
  private let choices: [(days: Int?, label: String)] = [
    (0, "Today"), (1, "Yesterday"), (2, "2 days ago"), (7, "Last week"), (nil, "Other..."),
  ]

  var body: some View {
    let calendar = JournalTimeZone.calendar(latitude: place.latitude, longitude: place.longitude)
    let date = JournalTimeZone.visitDate(daysAgo: daysAgo, input: input, calendar: calendar)
    NavigationStack {
      Form {
        Section("Restaurant") { Label(place.name, systemImage: "fork.knife") }
        Section("When did you visit?") {
          PalateWrapLayout {
            ForEach(choices, id: \.days) { option in
              PalateFilterButton(title: option.label, selected: daysAgo == option.days) {
                daysAgo = option.days
                input = ""
              }
            }
          }
          if daysAgo == nil {
            Text("Enter date (YYYY-MM-DD)").font(.footnote)
            TextField("2024-01-15", text: $input).keyboardType(.numbersAndPunctuation)
          }
          LabeledContent {
            if let date {
              Text(displayDate(date, in: calendar)).foregroundStyle(.green)
            } else {
              Text("Enter a valid date on or before today.").foregroundStyle(.orange)
            }
          } label: { Label("Visit date", systemImage: "calendar") }
        }
        Section("Notes (optional)") {
          TextField("What did you have? How was it?", text: $notes, axis: .vertical).lineLimit(3...8)
        }
        Button {
          guard let date else { return }
          let value = notes.trimmingCharacters(in: .whitespacesAndNewlines)
          editor.save { [place] in try JournalWrite.manual($0, place: place, date: date, notes: value) }
        } label: {
          if editor.saving { ProgressView() } else { Text("Add Visit").frame(maxWidth: .infinity) }
        }.disabled(date == nil).buttonStyle(.borderedProminent).controlSize(.large)
      }.scrollDismissesKeyboard(.interactively)
        .navigationTitle("Add Visit").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editor.dismiss() } } }
    }.disabled(editor.saving).interactiveDismissDisabled(editor.saving).modifier(editor.alert)
  }

  private func displayDate(_ date: Date, in calendar: Calendar) -> String {
    if calendar.isDateInToday(date) { return "Today" }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    let format = Date.FormatStyle(timeZone: calendar.timeZone).weekday(.abbreviated).month(.abbreviated).day()
    return date.formatted(
      calendar.isDate(date, equalTo: .now, toGranularity: .year) ? format : format.year())
  }
}
