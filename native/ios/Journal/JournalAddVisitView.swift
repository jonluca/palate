import SwiftUI

struct JournalAddVisitView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  let place: JournalPlace
  @State private var daysAgo: Int? = 0
  @State private var notes = ""
  @State private var saving = false
  @State private var error: String?
  @State private var input = ""
  private static let choices: [(days: Int, label: String)] = [
    (0, "Today"), (1, "Yesterday"), (2, "2 days ago"), (7, "Last week"),
  ]
  private func displayDate(_ date: Date, in calendar: Calendar) -> String {
    if calendar.isDateInToday(date) { return "Today" }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    let format = Date.FormatStyle(timeZone: calendar.timeZone).weekday(.abbreviated).month(.abbreviated).day()
    return date.formatted(
      calendar.isDate(date, equalTo: .now, toGranularity: .year) ? format : format.year())
  }
  var body: some View {
    let calendar = JournalTimeZone.calendar(latitude: place.latitude, longitude: place.longitude)
    let date = JournalTimeZone.visitDate(daysAgo: daysAgo, input: input, calendar: calendar)
    VStack(spacing: 0) {
      ZStack {
        Text("Add Visit").font(.subheadline.weight(.semibold))
        HStack {
          Button("Cancel") { dismiss() }.foregroundStyle(PalateStyle.blue)
          Spacer()
        }
      }.padding(16)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          section("Restaurant") {
            HStack(spacing: 12) {
              symbol("fork.knife", .blue)
              Text(place.name).fontWeight(.medium)
              Spacer()
            }.padding(16).background(PalateStyle.surface, in: .rect(cornerRadius: 12))
          }
          section("When did you visit?") {
            PalateWrapLayout {
              ForEach(Self.choices, id: \.days) { option in
                chip(option.label, selected: daysAgo == option.days) {
                  daysAgo = option.days
                  input = ""
                }
              }
              chip("Other...", selected: daysAgo == nil) { daysAgo = nil }
            }
            if daysAgo == nil {
              Text("Enter date (YYYY-MM-DD)").font(.footnote).foregroundStyle(
                PalateStyle.secondaryText)
              TextField("2024-01-15", text: $input).keyboardType(.numbersAndPunctuation)
                .padding(12).background(PalateStyle.surface, in: .rect(cornerRadius: 8))
            }
            HStack(spacing: 12) {
              symbol("calendar", date == nil ? .orange : .green)
              VStack(alignment: .leading) {
                Text("Visit date").font(.footnote).foregroundStyle(PalateStyle.muted)
                if let date {
                  Text(displayDate(date, in: calendar)).foregroundStyle(.green).fontWeight(.medium)
                } else {
                  Text("Enter a valid date on or before today.").foregroundStyle(.orange)
                }
              }
              Spacer()
            }.padding(16).background(
              (date == nil ? Color.orange : .green).opacity(0.10), in: .rect(cornerRadius: 12))
          }
          section("Notes (optional)") {
            TextField("What did you have? How was it?", text: $notes, axis: .vertical).lineLimit(
              3...8
            )
            .padding(12).frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            .background(PalateStyle.surface, in: .rect(cornerRadius: 8))
          }
          Button {
            if let date { save(date) }
          } label: {
            Group {
              if saving {
                ProgressView().tint(.white)
              } else {
                Text("Add Visit").fontWeight(.semibold)
              }
            }
            .frame(maxWidth: .infinity, minHeight: 50).background(
              PalateStyle.blue, in: .rect(cornerRadius: 14))
          }.disabled(saving || date == nil).opacity(date == nil ? 0.5 : 1).padding(.top, 8)
        }.padding(16)
      }.scrollDismissesKeyboard(.interactively)
    }.buttonStyle(.plain).background(Color.black).modifier(JournalErrorModifier(message: $error))
  }
  private func section<Content: View>(_ label: String, @ViewBuilder _ items: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 10) {
      Text(label.uppercased()).font(.footnote.weight(.semibold)).tracking(0.5).foregroundStyle(
        PalateStyle.muted)
      items()
    }
  }
  private func symbol(_ icon: String, _ color: Color) -> some View {
    Image(systemName: icon).foregroundStyle(color).frame(width: 40, height: 40).background(
      color.opacity(0.2), in: .circle)
  }
  private func chip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(label).font(.subheadline.weight(selected ? .semibold : .regular)).padding(
        .horizontal, 16
      ).padding(.vertical, 10).background(
        selected ? PalateStyle.blue : PalateStyle.surface, in: .capsule)
    }.accessibilityAddTraits(selected ? .isSelected : [])
  }
  private func save(_ date: Date) {
    guard !saving else { return }
    saving = true
    let (p, n) = (place, notes.trimmingCharacters(in: .whitespacesAndNewlines))
    Task {
      defer { saving = false }
      do {
        try await store.database.write { try JournalWrite.manual($0, place: p, date: date, notes: n) }
        store.changed()
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
}
