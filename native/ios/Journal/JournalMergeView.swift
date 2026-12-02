import SwiftUI

struct JournalMergeView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  let visit: JournalVisit
  @State private var choices: [JournalVisit] = []
  @State private var selected: JournalVisit?
  @State private var busy = false
  @State private var loading = true
  @State private var error: String?
  var body: some View {
    NavigationStack {
      List {
        Text(
          "Select a visit to merge into this one. All photos from the selected visit will be moved here."
        ).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.blue.opacity(0.10))
        if loading {
          ProgressView("Loading visits...")
        } else if choices.isEmpty {
          ContentUnavailableView("No other visits found to merge with.", systemImage: "photo.stack")
        }
        ForEach(choices) { v in
          Button {
            selected = v
          } label: {
            HStack(spacing: 12) {
              if let asset = v.preview.first {
                PhotoThumbnail(assetID: asset).frame(width: 64, height: 64).clipShape(
                  .rect(cornerRadius: 8))
              }
              VStack(alignment: .leading, spacing: 4) {
                Text(v.name ?? v.suggestion ?? "Unknown Location").font(
                  .subheadline.weight(.medium))
                Text(v.start.formatted(date: .complete, time: .omitted)).font(.caption)
                  .foregroundStyle(.secondary)
                HStack {
                  Label("\(v.photoCount) photos", systemImage: "photo")
                  Text(v.status.capitalized).foregroundStyle(
                    v.status == "confirmed" ? .green : v.status == "pending" ? .orange : .red)
                  if v.food { Text("🍽️") }
                }.font(.caption2)
              }
              Spacer()
              Image(systemName: "arrow.right.circle").foregroundStyle(.blue)
            }
          }.buttonStyle(.plain)
        }
      }.disabled(busy).navigationTitle("Merge Visits").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close") { dismiss() }.disabled(busy)
          }
        }
        .task(id: store.revision) {
          defer { loading = false }
          do {
            let (id, ms) = (visit.id, visit.start.timeIntervalSince1970 * 1000)
            choices = try await store.database.read { db in
              try db.rows(
                "\(JournalRead.visitSQL) WHERE v.id<>? ORDER BY abs(v.startTime-?),v.id LIMIT 50",
                [.text(id), .real(ms)]
              ).map(JournalVisit.init)
            }
          } catch { self.error = error.localizedDescription }
        }
    }
    .confirmationDialog(
      "Merge Visits",
      isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
      titleVisibility: .visible, presenting: selected
    ) { v in
      Button("Merge", role: .destructive) {
        guard !busy else { return }
        let target = visit.id
        busy = true
        Task {
          defer { busy = false }
          do {
            try await store.database.write {
              try JournalWrite.merge($0, target: target, source: v.id)
            }
            store.changed()
            dismiss()
          } catch { self.error = error.localizedDescription }
        }
      }
    } message: { v in
      Text(
        "Merge “\(v.name ?? v.suggestion ?? "Unknown")” (\(v.photoCount) photos) into this visit?"
      )
    }
    .interactiveDismissDisabled(busy)
    .presentationDetents([.fraction(0.8), .large]).presentationDragIndicator(.visible)
    .modifier(JournalErrorModifier(message: $error))
  }
}
