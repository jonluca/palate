import SwiftUI

struct JournalMergeDuplicatesView: View {
  struct Group: Identifiable, Sendable {
    var id: String { visits[0].id }
    let name: String
    let visits: [JournalVisit]
  }
  @Environment(PalateStore.self) private var store
  @State private var groups: [Group] = []
  @State private var targets: [Group] = []
  @State private var confirm = false
  @State private var loaded = false
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    List {
      if !groups.isEmpty {
        Button("Merge all \(groups.count) groups") {
          targets = groups
          confirm = true
        }
      }
      ForEach(groups) { group in
        Section(group.name) {
          ForEach(group.visits) { v in
            LabeledContent(
              v.start.formatted(date: .abbreviated, time: .shortened),
              value: "\(v.photoCount) photos")
          }
          Button("Merge these visits") {
            targets = [group]
            confirm = true
          }
        }
      }
      if loaded && groups.isEmpty {
        ContentUnavailableView(
          "No duplicate visits", systemImage: "checkmark.circle",
          description: Text("Confirmed visits to the same restaurant within 12 hours appear here."))
      }
    }
    .navigationTitle("Merge duplicates").disabled(busy)
    .task(id: store.revision) {
      do {
        groups = try await store.database.read { db in
          var groups = [Group]()
          var current = [JournalVisit]()
          var latest = Date.distantPast
          func finish() {
            if current.count > 1 { groups.append(Group(name: current[0].title, visits: current)) }
          }
          try db.forEach(
            """
            SELECT v.*,r.name restaurantName FROM visits v JOIN restaurants r ON r.id=v.restaurantId WHERE status='confirmed'
            ORDER BY v.restaurantId,v.startTime,v.id
            """
          ) { row in
            let v = JournalVisit(row)
            if current.first?.restaurantID != v.restaurantID
              || v.start.timeIntervalSince(latest) > 43_200
            {
              finish()
              current = []
              latest = .distantPast
            }
            current.append(v)
            latest = max(latest, v.end)
          }
          finish()
          return groups
        }
        loaded = true
      } catch { self.error = error.localizedDescription }
    }
    .confirmationDialog("Merge selected visits?", isPresented: $confirm, titleVisibility: .visible)
    {
      Button("Merge", role: .destructive) {
        let groups = targets
        busy = true
        Task {
          defer { busy = false }
          do {
            try await store.database.write { db in
              for group in groups {
                for source in group.visits.dropFirst() {
                  try JournalWrite.merge(db, target: group.id, source: source.id)
                }
              }
            }
            store.changed()
          } catch { self.error = error.localizedDescription }
        }
      }
    } message: {
      Text("Each group will keep its earliest visit and combine its photos.")
    }
    .modifier(JournalErrorModifier(message: $error))
  }
}
