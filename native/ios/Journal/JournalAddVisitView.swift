import SwiftUI

struct JournalAddVisitView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  let place: JournalPlace
  @State private var date = Date()
  @State private var notes = ""
  @State private var saving = false
  @State private var error: String?
  @State private var other = false
  @State private var input = ""
  private let days = [0, 1, 2, 7]
  private let labels = ["Today", "Yesterday", "2 days ago", "Last week"]
  private var displayDate: String {
    if Calendar.current.isDateInToday(date) { return "Today" }
    if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
    let format = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
    return date.formatted(
      Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? format : format.year())
  }
  var body: some View {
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
              ForEach(days.indices, id: \.self) { index in
                let option =
                  Calendar.current.date(byAdding: .day, value: -days[index], to: Date()) ?? .now
                chip(
                  labels[index],
                  selected: !other && Calendar.current.isDate(option, inSameDayAs: date)
                ) {
                  other = false
                  input = ""
                  date = option
                }
              }
              chip("Other...", selected: other) { other = true }
            }
            if other {
              Text("Enter date (YYYY-MM-DD)").font(.footnote).foregroundStyle(
                PalateStyle.secondaryText)
              TextField("2024-01-15", text: $input).keyboardType(.numbersAndPunctuation)
                .padding(12).background(PalateStyle.surface, in: .rect(cornerRadius: 8))
                .onChange(of: input) { _, value in if let day = parse(value) { date = day } }
            }
            HStack(spacing: 12) {
              symbol("calendar", .green)
              VStack(alignment: .leading) {
                Text("Visit date").font(.footnote).foregroundStyle(PalateStyle.muted)
                Text(displayDate).foregroundStyle(.green).fontWeight(.medium)
              }
              Spacer()
            }.padding(16).background(.green.opacity(0.10), in: .rect(cornerRadius: 12))
          }
          section("Notes (optional)") {
            TextField("What did you have? How was it?", text: $notes, axis: .vertical).lineLimit(
              3...8
            )
            .padding(12).frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            .background(PalateStyle.surface, in: .rect(cornerRadius: 8))
          }
          Button(action: save) {
            Group {
              if saving {
                ProgressView().tint(.white)
              } else {
                Text("Add Visit").fontWeight(.semibold)
              }
            }
            .frame(maxWidth: .infinity, minHeight: 50).background(
              PalateStyle.blue, in: .rect(cornerRadius: 14))
          }.disabled(saving).padding(.top, 8)
        }.padding(16)
      }.scrollDismissesKeyboard(.interactively)
    }.buttonStyle(.plain).background(Color.black).modifier(JournalErrorModifier(message: $error))
  }
  private func parse(_ input: String) -> Date? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let format: String
    if value.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
      format = "yyyy-MM-dd"
    } else if value.wholeMatch(of: /[0-9]{1,2}\/[0-9]{1,2}\/[0-9]{4}/) != nil {
      format = "M/d/yyyy"
    } else {
      return nil
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    formatter.isLenient = false
    guard let day = formatter.date(from: value), day <= .now else { return nil }
    return day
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
  private func save() {
    guard !saving else { return }
    saving = true
    let (p, d, n) = (place, date, notes.trimmingCharacters(in: .whitespacesAndNewlines))
    Task {
      defer { saving = false }
      do {
        try await store.database.write { try JournalWrite.manual($0, place: p, date: d, notes: n) }
        store.changed()
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
}
