import SwiftUI

struct JournalQuickActionsView: View {
  @Environment(PalateStore.self) private var store
  @State private var entries: [JournalReviewManifest.Entry] = []
  @State private var labels: [String: Set<String>] = [:]
  @State private var selected = Set<String>()
  @State private var threshold = 2
  @State private var action: String?
  @State private var targets: [JournalReviewManifest.Entry] = []
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    List {
      Section("Calendar matches") {
        button("Approve exact matches", entries.filter { $0.exact != nil })
      }
      Section("Photo count") {
        Stepper("Fewer than \(threshold) photos", value: $threshold, in: 1...100)
        button("Skip low photo counts", entries.filter { $0.photoCount < threshold })
      }
      Section("Food and restaurant matches") {
        button("Skip non-food visits", entries.filter { !$0.food })
        button(
          "Skip visits without a Michelin match",
          entries.filter { !$0.primary && $0.suggestionCount == 0 })
      }
      if !labels.isEmpty {
        Section {
          DisclosureGroup("Food labels") {
            ForEach(labels.keys.sorted(), id: \.self) { label in
              Toggle(
                "\(label) (\(labels[label]?.count ?? 0))",
                isOn: Binding(
                  get: { selected.contains(label) },
                  set: { if $0 { selected.insert(label) } else { selected.remove(label) } }))
            }
          }
          let ids = selected.reduce(into: Set<String>()) { $0.formUnion(labels[$1] ?? []) }
          button("Skip matching food labels", entries.filter { ids.contains($0.id) })
        }
      }
      Section { button("Skip all pending visits", entries) }
    }.disabled(busy).navigationTitle("Quick actions")
      .task(id: store.revision) {
        do {
          let (e, l) = try await store.database.read { db in
            var labels = [String: Set<String>]()
            try db.forEach(
              """
              SELECT DISTINCT v.id,json_extract(j.value,'$.label') label FROM visits v JOIN photos p ON p.visitId=v.id,
              json_each(CASE WHEN json_valid(p.foodLabels) THEN p.foodLabels END) j WHERE v.status='pending'
              """
            ) { row in
              if let id = row.string("id"), let label = row.string("label") {
                labels[label, default: []].insert(id)
              }
            }
            return (try JournalReviewManifest.load(db).entries, labels)
          }
          entries = e
          labels = l
        } catch { self.error = error.localizedDescription }
      }
      .confirmationDialog(
        action ?? "",
        isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
        titleVisibility: .visible, presenting: action
      ) { title in
        Button("\(title) (\(targets.count))", role: title.hasPrefix("Approve") ? nil : .destructive)
        { apply(title, records: targets) }
      } message: { _ in
        Text("This will update \(targets.count) pending visits.")
      }
      .modifier(JournalErrorModifier(message: $error))
  }
  private func button(_ title: String, _ visits: [JournalReviewManifest.Entry]) -> some View {
    Button {
      targets = visits
      action = title
    } label: {
      HStack {
        Text(title)
        Spacer()
        Text("\(visits.count)").monospacedDigit()
      }
    }.disabled(visits.isEmpty)
  }
  private func apply(_ title: String, records: [JournalReviewManifest.Entry]) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.database.write { db in
          if title.hasPrefix("Approve") {
            try JournalReviewManifest.approve(db, records: records)
          } else {
            let json = String(decoding: try JSONEncoder().encode(records.map(\.id)), as: UTF8.self)
            try db.execute(
              "UPDATE visits SET status='rejected',updatedAt=? WHERE status='pending' AND id IN (SELECT value FROM json_each(?))",
              [JournalWrite.now, .text(json)])
          }
        }
        store.changed()
      } catch { self.error = error.localizedDescription }
    }
  }
}
