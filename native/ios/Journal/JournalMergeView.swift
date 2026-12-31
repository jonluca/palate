import SwiftUI

struct JournalMergeView: View {
  let visit: JournalVisit
  private var editor = JournalEditor()
  @State private var choices: [JournalVisit]?
  @State private var selected: JournalVisit?

  var body: some View {
    NavigationStack {
      List {
        Text("Select a visit to merge into this one. All photos from the selected visit will be moved here.")
          .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.blue.opacity(0.10))
        if let choices {
          if choices.isEmpty {
            ContentUnavailableView("No other visits found to merge with.", systemImage: "photo.stack")
          }
          ForEach(choices) { v in
            Button { selected = v } label: {
              HStack(spacing: 12) {
                if let asset = v.preview.first {
                  PhotoThumbnail(assetID: asset).frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 4) {
                  Text(v.name ?? v.suggestion ?? "Unknown Location").font(.subheadline.weight(.medium))
                  Text(JournalTimeZone.date(v)).font(.caption).foregroundStyle(.secondary)
                  HStack {
                    Label("\(v.photoCount) photos", systemImage: "photo")
                    Text(v.status.rawValue.capitalized).foregroundStyle(v.status.color)
                    if v.food { Text("🍽️") }
                  }.font(.caption2)
                }
                Spacer()
                Image(systemName: "arrow.right.circle").foregroundStyle(.blue)
              }
            }.buttonStyle(.plain)
          }
        } else {
          ProgressView("Loading visits...")
        }
      }.navigationTitle("Merge Visits").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { editor.dismiss() } } }
        .task(id: editor.store.revision) {
          do {
            let matches = try await editor.store.database.read { [visit] in try JournalRead.mergeCandidates($0, for: visit) }
            try Task.checkCancellation()
            choices = matches
          } catch {
            guard !Task.isCancelled else { return }
            if choices == nil { choices = [] }
            editor.error = error.localizedDescription
          }
        }
    }
    .confirmationDialog(
      "Merge Visits", isPresented: $selected.isPresent(),
      titleVisibility: .visible, presenting: selected
    ) { v in
      Button("Merge", role: .destructive) {
        editor.save { [visit] in try JournalWrite.merge($0, target: visit.id, source: v.id) }
      }
    } message: { v in
      Text("Merge “\(v.name ?? v.suggestion ?? "Unknown")” (\(v.photoCount) photos) into this visit?")
    }
    .disabled(editor.saving).interactiveDismissDisabled(editor.saving)
    .presentationDetents([.fraction(0.8), .large]).presentationDragIndicator(.visible)
    .modifier(editor.alert)
  }
}
