import SwiftUI

struct PhotoKeywordsView: View {
  private struct Keyword: Identifiable, Sendable {
    let id: Int
    let name: String
    let enabled: Bool
    let builtIn: Bool
  }

  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @State private var keywords: [Keyword] = []
  @State private var newKeyword = ""
  @State private var search = ""
  @State private var working = false
  @State private var notice: String?
  @State private var confirmReset = false

  var body: some View {
    List {
      Section("Add a keyword") {
        HStack {
          TextField("Food label", text: $newKeyword).textInputAutocapitalization(.never)
            .autocorrectionDisabled().onSubmit(add)
          Button("Add", action: add).disabled(
            newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      Section {
        Button("Reclassify Photos") {
          mutate {
            let count = try await Self.reclassify(database: store.database)
            notice = "Updated \(count.formatted()) photos using their saved labels."
          }
        }
        Button("Reset to Defaults", role: .destructive) { confirmReset = true }
        if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
      } footer: {
        Text(
          "Reclassifying uses saved image labels and updates the food status of existing visits.")
      }
      Section("Keywords") {
        ForEach(
          keywords.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        ) {
          keyword in
          Toggle(
            keyword.name,
            isOn: Binding(
              get: { keyword.enabled },
              set: { enabled in
                mutate {
                  try await store.database.write { db in
                    try db.execute(
                      "UPDATE food_keywords SET enabled=? WHERE id=?",
                      [.integer(enabled ? 1 : 0), .integer(Int64(keyword.id))])
                  }
                }
              })
          )
          .swipeActions {
            if !keyword.builtIn {
              Button("Delete", role: .destructive) {
                mutate {
                  try await store.database.write { db in
                    try db.execute(
                      "DELETE FROM food_keywords WHERE id=? AND isBuiltIn=0",
                      [.integer(Int64(keyword.id))])
                  }
                }
              }
            }
          }
        }
      }
    }
    .navigationTitle("Food Keywords").searchable(text: $search)
    .disabled(working || scan.isWorking)
    .overlay {
      if working {
        ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 10))
      }
    }
    .confirmationDialog(
      "Reset food keywords?", isPresented: $confirmReset, titleVisibility: .visible
    ) {
      Button("Reset to Defaults", role: .destructive) {
        mutate {
          try await store.database.write { db in
            try db.execute("DELETE FROM food_keywords WHERE isBuiltIn=0")
            try db.execute("UPDATE food_keywords SET enabled=1 WHERE isBuiltIn=1")
          }
        }
      }
    } message: {
      Text("This removes custom keywords and enables all built-in keywords.")
    }
    .task { await reload() }
  }

  private func add() {
    let name = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !name.isEmpty else { return }
    mutate {
      try await store.database.write { db in
        try db.execute(
          "INSERT INTO food_keywords(keyword,enabled,isBuiltIn,createdAt) VALUES(?,1,0,?)",
          [.text(name), .integer(Int64(Date().timeIntervalSince1970 * 1000))])
      }
      newKeyword = ""
    }
  }

  private func mutate(_ action: @escaping @MainActor () async throws -> Void) {
    guard !working, !scan.isWorking else { return }
    working = true
    notice = nil
    Task {
      defer { working = false }
      do {
        try await scan.withKeywordChanges(action)
        store.changed()
        await reload()
      } catch { notice = error.localizedDescription }
    }
  }

  private func reload() async {
    do {
      keywords = try await store.database.read { db in
        try db.rows("SELECT id,keyword,enabled,isBuiltIn FROM food_keywords ORDER BY keyword")
          .compactMap {
            row in
            guard let id = row.int("id"), let name = row.string("keyword") else { return nil }
            return Keyword(
              id: id, name: name, enabled: row.int("enabled") == 1,
              builtIn: row.int("isBuiltIn") == 1)
          }
      }
    } catch { notice = error.localizedDescription }
  }

  private static func reclassify(database: PalateDatabase) async throws -> Int {
    try await database.write { db in
      let enabled = Set(
        try db.rows("SELECT keyword FROM food_keywords WHERE enabled=1").compactMap {
          $0.string("keyword")?.lowercased()
        })
      var count = 0
      var cursor: Int64 = .min
      while true {
        let page = try db.rows(
          "SELECT rowid,id,allLabels FROM photos WHERE rowid>? AND allLabels IS NOT NULL ORDER BY rowid LIMIT 256",
          [.integer(cursor)])
        guard let last = page.last?.int("rowid") else { break }
        cursor = Int64(last)
        for row in page {
          guard let id = row.string("id"), let raw = row.string("allLabels"),
            let labels = try? JSONDecoder().decode(
              [PhotoFoodAnalyzer.Label].self, from: Data(raw.utf8))
          else { continue }
          let matches = labels.filter {
            enabled.contains($0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
          }
          let payload =
            matches.isEmpty
            ? SQLValue.null
            : .text(String(decoding: try JSONEncoder().encode(matches), as: UTF8.self))
          try db.execute(
            "UPDATE photos SET foodDetected=?,foodLabels=?,foodConfidence=? WHERE id=?",
            [
              .integer(matches.isEmpty ? 0 : 1), payload,
              matches.map(\.confidence).max().map { .real(Double($0)) } ?? .null, .text(id),
            ])
          count += 1
        }
      }
      try db.execute(
        "UPDATE visits SET foodProbable=EXISTS(SELECT 1 FROM photos WHERE visitId=visits.id AND foodDetected=1)"
      )
      return count
    }
  }
}
