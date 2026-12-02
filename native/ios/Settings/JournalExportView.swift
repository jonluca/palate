import SwiftUI

struct JournalExportView: View {
  @Environment(PalateStore.self) private var store
  @State private var format = "json"
  @State private var status = "confirmed"
  @State private var photos = true
  @State private var busy = false
  @State private var output: URL?
  @State private var error: String?
  var body: some View {
    Form {
      Picker("Format", selection: $format) {
        Text("JSON").tag("json")
        Text("CSV").tag("csv")
      }
      Picker("Visits", selection: $status) {
        ForEach(["confirmed", "pending", "rejected", "all"], id: \.self) {
          Text($0.capitalized).tag($0)
        }
      }
      if format == "json" { Toggle("Include photo metadata", isOn: $photos) }
      Button("Prepare Export") {
        Task {
          busy = true
          error = nil
          output = nil
          defer { busy = false }
          do {
            PalateReporting.event("export_started", fields: ["format": format])
            output = try await store.database.export(
              format: format, status: status, includePhotos: photos)
          } catch { self.error = error.localizedDescription }
        }
      }
      if let output {
        ShareLink(item: output) { Label("Share Export", systemImage: "square.and.arrow.up") }
      }
      if busy { ProgressView("Preparing export…") }
      if let error { Text(error).foregroundStyle(.red) }
    }.navigationTitle("Export Visits").disabled(busy)
      .onChange(of: format) { output = nil }.onChange(of: status) { output = nil }.onChange(
        of: photos
      ) { output = nil }
  }
}
