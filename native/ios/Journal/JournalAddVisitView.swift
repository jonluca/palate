import SwiftUI

struct JournalAddVisitView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  let place: JournalPlace
  @State private var date = Date()
  @State private var notes = ""
  @State private var saving = false
  @State private var error: String?
  var body: some View {
    NavigationStack {
      Form {
        Section("Restaurant") { Label(place.name, systemImage: "fork.knife") }
        Section("Visit date") {
          Menu("Quick dates") {
            ForEach([0, 1, 2, 7], id: \.self) { days in
              Button([0: "Today", 1: "Yesterday", 2: "2 days ago", 7: "Last week"][days] ?? "") {
                date = Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .now
              }
            }
          }
          DatePicker("Visited on", selection: $date, in: ...Date())
        }
        Section("Notes") {
          TextField("Visit notes", text: $notes, axis: .vertical).lineLimit(3...8)
        }
      }.navigationTitle("Add visit").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(saving) }
        }
    }.modifier(JournalErrorModifier(message: $error))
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
