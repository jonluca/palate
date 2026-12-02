import SwiftUI

struct JournalRestaurantEditView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State var place: JournalPlace
  @State private var search = false
  @State private var saving = false
  @State private var error: String?

  var body: some View {
    NavigationStack {
      Form {
        Button("Look up restaurant details") { search = true }
        Section("Restaurant") {
          TextField("Name", text: $place.name)
          TextField("Address", text: $place.address)
          TextField("Cuisine", text: $place.cuisine)
          TextField("Phone", text: $place.phone).keyboardType(.phonePad)
          TextField("Website", text: $place.website).keyboardType(.URL).textInputAutocapitalization(
            .never)
          Picker("Price level", selection: $place.price) {
            Text("Unspecified").tag(0)
            ForEach(1...4, id: \.self) { Text(String(repeating: "$", count: $0)).tag($0) }
          }
        }
        Section("Notes") { TextField("Personal notes", text: $place.notes, axis: .vertical) }
      }.navigationTitle("Edit restaurant").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") { save() }.disabled(
              saving || place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
    }
    .sheet(isPresented: $search) {
      JournalPlacePicker(
        latitude: place.latitude, longitude: place.longitude, initialQuery: place.name
      ) { found in
        place.name = found.name
        if !found.address.isEmpty { place.address = found.address }
        if !found.phone.isEmpty { place.phone = found.phone }
        if !found.website.isEmpty { place.website = found.website }
        if !found.cuisine.isEmpty { place.cuisine = found.cuisine }
        if found.price > 0 { place.price = found.price }
        search = false
      }
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func save() {
    guard !saving else { return }
    let p = place
    saving = true
    Task {
      defer { saving = false }
      do {
        try await store.database.write { db in
          try JournalWrite.register(db, p)
          try db.execute(
            """
            UPDATE restaurants SET name=?,latitude=?,longitude=?,address=?,cuisine=?,phone=?,website=?,priceLevel=?,notes=? WHERE id=?
            """,
            [
              .text(p.name), .real(p.latitude), .real(p.longitude),
              JournalWrite.optional(p.address), JournalWrite.optional(p.cuisine),
              JournalWrite.optional(p.phone), JournalWrite.optional(p.website),
              p.price > 0 ? .integer(Int64(p.price)) : .null, JournalWrite.optional(p.notes),
              .text(p.id),
            ])
        }
        store.changed()
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
}
