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
  @State private var expanded = false
  @State private var confirmation: Confirmation?
  @State private var labeled = 0
  @State private var classified: Int?
  @State private var operations: Set<Edit> = []
  @State private var notice: String?
  private var name: String { newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

  private enum Confirmation {
    case remove(Keyword), reset, reclassify(Int)

    var prompt: (title: String, message: String) {
      switch self {
      case .remove(let keyword):
        ("Remove Keyword", "Remove “\(keyword.name)” from food detection?")
      case .reset:
        ("Reset to Defaults", "This will re-enable all built-in keywords and remove any custom keywords you added.")
      case .reclassify(let count):
        ("Reclassify Photos", "This will re-evaluate \(count.formatted()) photos with the current keyword settings. This may take a while.")
      }
    }
  }

  private enum Edit: Hashable, Sendable {
    case add(String), toggle(Int, enabled: Bool), remove(Int), reset

    func apply(_ db: SQLiteConnection) throws {
      switch self {
      case .add(let name):
        try db.execute("INSERT INTO food_keywords(keyword,enabled,isBuiltIn,createdAt) VALUES(?,1,0,?)",
                       [.text(name), JournalWrite.now])
      case .toggle(let id, let enabled):
        try db.execute("UPDATE food_keywords SET enabled=? WHERE id=?",
                       [.integer(enabled ? 1 : 0), .integer(Int64(id))])
      case .remove(let id):
        try db.execute("DELETE FROM food_keywords WHERE id=? AND isBuiltIn=0", [.integer(Int64(id))])
      case .reset:
        try db.execute("DELETE FROM food_keywords WHERE isBuiltIn=0")
        try db.execute("UPDATE food_keywords SET enabled=1 WHERE isBuiltIn=1")
      }
    }
  }

  var body: some View {
    SettingsUI.Card {
      Button { expanded.toggle() } label: {
        let enabled = keywords.filter(\.enabled).count
        let custom = keywords.filter { !$0.builtIn }.count
        SettingsUI.Row(
          title: "Food Detection Keywords",
          detail: "\(enabled) of \(keywords.count) keywords enabled"
            + (custom == 0 ? "" : " (\(custom) custom)"),
          symbol: "fork.knife", color: .orange, disclosure: expanded ? "chevron.up" : "chevron.down"
        )
      }.buttonStyle(.plain)
      if expanded {
        if let classified {
          ProgressView(
            "Reclassifying photos…", value: Double(classified), total: Double(max(labeled, 1))
          ).tint(.orange)
          Text("\(classified.formatted()) / \(labeled.formatted())").font(.caption)
        }
        HStack {
          TextField("Add custom keyword...", text: $newKeyword).textInputAutocapitalization(.never)
            .autocorrectionDisabled().onSubmit(add).padding(10).background(
              SettingsUI.background, in: .rect(cornerRadius: 10))
          Button(action: add) { Image(systemName: "plus").frame(minWidth: 32, minHeight: 32) }
            .buttonStyle(.borderedProminent).tint(.orange).accessibilityLabel("Add keyword")
            .disabled(name.isEmpty || operations.contains(.add(name)))
        }
        ScrollView {
          PalateWrapLayout {
            ForEach(keywords) { keyword in
              Button {
                mutate(.toggle(keyword.id, enabled: !keyword.enabled))
              } label: {
                HStack(spacing: 4) {
                  if keyword.enabled { Image(systemName: "checkmark").font(.caption2) }
                  Text(keyword.name)
                  if !keyword.builtIn { Image(systemName: "person.fill").font(.caption2) }
                }.font(.footnote.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 6)
                  .foregroundStyle(keyword.enabled ? Color.orange : .secondary)
                  .background(
                    keyword.enabled ? Color.orange.opacity(0.17) : SettingsUI.background,
                    in: .capsule)
              }.buttonStyle(.plain).accessibilityValue(keyword.enabled ? "Enabled" : "Disabled")
                .contextMenu {
                  if !keyword.builtIn {
                    Button("Remove Keyword", role: .destructive) { confirmation = .remove(keyword) }
                  }
                }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: min(245, CGFloat(max(1, keywords.count)) * 27)).scrollIndicators(.visible)
        HStack {
          SettingsUI.Action(
            title: "Reclassify", symbol: "arrow.triangle.2.circlepath", color: .orange
          ) { confirmation = .reclassify(labeled) }
          .disabled(scan.isWorking || classified != nil || labeled == 0)
          SettingsUI.Action(title: "Reset", symbol: "arrow.counterclockwise", color: .gray) {
            confirmation = .reset
          }.disabled(operations.contains(.reset))
        }
        Label("Tap to toggle, long-press custom keywords to remove", systemImage: "info.circle")
          .font(.caption).foregroundStyle(.secondary)
        if labeled > 0 {
          Text("\(labeled.formatted()) photos with saved labels available for reclassification")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
    }
    .task(id: store.revision) { await reload() }
    .task(id: expanded ? store.revision : nil) {
      guard expanded else { return }
      do {
        labeled = try await store.database.read { db in
          try db.first("SELECT count(*) AS n FROM photos WHERE allLabels IS NOT NULL")?.int("n") ?? 0
        }
      } catch { notice = error.localizedDescription }
    }
    .alert(confirmation?.prompt.title ?? "", isPresented: $confirmation.isPresent(), presenting: confirmation) { action in
      Button("Cancel", role: .cancel) {}
      switch action {
      case .reset: Button("Reset", role: .destructive) { mutate(.reset) }
      case .remove(let item): Button("Remove", role: .destructive) { mutate(.remove(item.id)) }
      case .reclassify: Button("Reclassify", action: reclassify)
      }
    } message: { Text($0.prompt.message) }
  }

  private func add() {
    guard !name.isEmpty else { return }
    guard !keywords.contains(where: { $0.name == name }) else {
      notice = "Keyword already exists"
      return
    }
    mutate(.add(name))
  }

  private func mutate(_ edit: Edit) {
    guard operations.insert(edit).inserted else { return }
    notice = nil
    Task {
      defer { operations.remove(edit) }
      do {
        try await store.withDataOperation {
          try await store.database.write { try edit.apply($0) }
        }
        if edit == .add(name) { newKeyword = "" }
        store.changed()
      } catch { notice = error.localizedDescription }
    }
  }

  private func reclassify() {
    guard !scan.isWorking, classified == nil else { return }
    classified = 0
    notice = nil
    Task {
      defer { classified = nil }
      do {
        try await scan.withKeywordChanges {
          let (updates, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
          let progress = Task { for await value in updates { classified = value } }
          defer {
            continuation.finish()
            progress.cancel()
          }
          let count = try await Self.reclassify(database: store.database, progress: continuation)
          notice = "Reclassified \(count.formatted()) photos"
        }
        store.changed()
      } catch { notice = error.localizedDescription }
    }
  }

  private func reload() async {
    do {
      keywords = try await store.database.read { db in
        try db.rows(
          "SELECT id,keyword,enabled,isBuiltIn FROM food_keywords ORDER BY enabled DESC, keyword"
        )
        .compactMap { row -> Keyword? in
          guard let id = row.int("id"), let name = row.string("keyword") else { return nil }
          return Keyword(
            id: id, name: name, enabled: row.int("enabled") == 1,
            builtIn: row.int("isBuiltIn") == 1)
        }
      }
    } catch { notice = error.localizedDescription }
  }

  private static func reclassify(database: PalateDatabase, progress: AsyncStream<Int>.Continuation)
    async throws -> Int
  {
    try await database.write { db in
      let keywords = try db.rows("SELECT keyword FROM food_keywords WHERE enabled=1")
      let enabled = Set(keywords.compactMap { $0.string("keyword")?.lowercased() })
      // Photos share a small label vocabulary. Reuse decisions only while
      // this transaction holds the same set of enabled keywords.
      var membership = [String: Bool]()
      let decoder = JSONDecoder()
      // The update compares JSON bytes. Fix key order across encodes and launches.
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      var count = 0
      var cursor: Int64 = .min
      while true {
        try Task.checkCancellation()
        let page = try db.rows(
          "SELECT rowid,id,allLabels FROM photos WHERE rowid>? AND allLabels IS NOT NULL ORDER BY rowid LIMIT 256",
          [.integer(cursor)])
        guard let last = page.last?.int("rowid") else { break }
        cursor = Int64(last)
        for row in page {
          count += 1
          guard row.string("id") != nil, let raw = row.string("allLabels"),
            let labels = try? decoder.decode([PhotoFoodAnalyzer.Label].self, from: Data(raw.utf8))
          else { continue }
          let matches = labels.filter { label in
            if let cached = membership[label.label] { return cached }
            let match = enabled.contains(label.normalized)
            if membership.count < 4096 { membership[label.label] = match }
            return match
          }
          let payload: SQLValue = matches.isEmpty
            ? .null : .text(String(decoding: try encoder.encode(matches), as: UTF8.self))
          // Avoid rebuilding food and preview index entries on unchanged photos.
          try db.execute(
            """
            UPDATE photos SET foodDetected=?1,foodLabels=?2,foodConfidence=?3
            WHERE rowid=?4 AND (foodDetected IS NOT ?1 OR foodLabels IS NOT ?2 OR foodConfidence IS NOT ?3)
            """, [
              .integer(matches.isEmpty ? 0 : 1), payload,
              matches.lazy.map(\.confidence).max().map { .real(Double($0)) } ?? .null, row["rowid"],
            ])
        }
        progress.yield(count)
      }
      try db.execute(PhotoFoodAnalyzer.updateVisits)
      try Task.checkCancellation()
      return count
    }
  }
}
