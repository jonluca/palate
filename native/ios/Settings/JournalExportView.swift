import SwiftUI

struct JournalExportView: View {
  @Environment(PalateStore.self) private var store
  @State private var choose = false
  @State private var busy = false
  @State private var share: ExportFile?
  @State private var error: String?
  private struct ExportFile: Identifiable {
    let url: URL
    var id: URL { url }
  }
  private struct Share: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
      UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
  }
  var body: some View {
    SettingsUI.Card {
      HStack {
        SettingsUI.Row(
          title: "Export Visits", detail: "Download confirmed visits as CSV or JSON",
          symbol: "square.and.arrow.up", color: .cyan)
        if busy {
          ProgressView()
        } else {
          Button("Export") { choose = true }.buttonStyle(.bordered)
        }
      }
      if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }.alert("Export Data", isPresented: $choose) {
      Button("JSON (Full Data)") { export("json") }
      Button("CSV (Spreadsheet)") { export("csv") }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Choose export format:")
    }
    .sheet(item: $share) { Share(url: $0.url) }
  }

  private func export(_ format: String) {
    guard !busy else { return }
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        PalateReporting.event("export_started", fields: ["format": format])
        share = ExportFile(
          url: try await store.withDataOperation {
            try await store.database.export(
              format: format, status: "confirmed", includePhotos: format == "json")
          })
      } catch { self.error = error.localizedDescription }
    }
  }
}
