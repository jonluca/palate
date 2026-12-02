import SwiftUI

struct JournalMergeView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  let visit: JournalVisit
  @State private var choices: [JournalVisit] = []
  @State private var selected: JournalVisit?
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    NavigationStack {
      List {
        if choices.isEmpty { Text("No other visits available").foregroundStyle(.secondary) }
        ForEach(choices) { v in
          Button {
            selected = v
          } label: {
            JournalVisitRow(visit: v)
          }.buttonStyle(.plain)
        }
      }.disabled(busy).navigationTitle("Merge visits").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .task(id: store.revision) {
          do {
            let (id, ms) = (visit.id, visit.timestamp)
            choices = try await store.database.read { db in
              try db.rows(
                "\(JournalRead.visitSQL) WHERE v.id<>? ORDER BY abs(v.startTime-?),v.id LIMIT 50",
                [.text(id), .integer(ms)]
              ).map(JournalVisit.init)
            }
          } catch { self.error = error.localizedDescription }
        }
    }
    .confirmationDialog(
      "Merge into this visit?",
      isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
      titleVisibility: .visible, presenting: selected
    ) { v in
      Button("Merge visits", role: .destructive) {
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
        "Photos from \(v.title) on \(v.start.formatted(date:.abbreviated,time:.shortened)) will move to this visit."
      )
    }
    .modifier(JournalErrorModifier(message: $error))
  }
}
