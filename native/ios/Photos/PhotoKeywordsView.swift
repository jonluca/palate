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
  @State private var confirmReclassify = false
  @State private var removing: Keyword?
  @State private var labeled = 0
  @State private var classified: Int?
  private enum Operation: Hashable {
    case add
    case toggle(Int)
    case remove(Int)
    case reset, reclassify
  }
  @State private var operations: Set<Operation> = []
  @State private var notice: String?
  @State private var confirmReset = false

  var body: some View {
    SettingsUI.Card {
      Button {
        expanded.toggle()
      } label: {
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
            .disabled(
              newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || operations.contains(.add))
        }
        ScrollView {
          Flow {
            ForEach(keywords) { keyword in
              Button {
                toggle(keyword)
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
                    Button("Remove Keyword", role: .destructive) { removing = keyword }
                  }
                }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: min(245, CGFloat(max(1, keywords.count)) * 27)).scrollIndicators(.visible)
        HStack {
          SettingsUI.Action(
            title: "Reclassify", symbol: "arrow.triangle.2.circlepath", color: .orange
          ) { confirmReclassify = true }
          .disabled(scan.isWorking || operations.contains(.reclassify) || labeled == 0)
          SettingsUI.Action(title: "Reset", symbol: "arrow.counterclockwise", color: .gray) {
            confirmReset = true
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
          try db.rows("SELECT count(*) AS n FROM photos WHERE allLabels IS NOT NULL").first?.int(
            "n") ?? 0
        }
      } catch { notice = error.localizedDescription }
    }
    .alert("Reset to Defaults", isPresented: $confirmReset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset", role: .destructive) {
        mutate(.reset) {
          try await store.database.write { db in
            try db.execute("DELETE FROM food_keywords WHERE isBuiltIn=0")
            try db.execute("UPDATE food_keywords SET enabled=1 WHERE isBuiltIn=1")
          }
        }
      }
    } message: {
      Text("This will re-enable all built-in keywords and remove any custom keywords you added.")
    }
    .alert(
      "Remove Keyword",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { item in
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) {
        mutate(.remove(item.id)) {
          try await store.database.write {
            try $0.execute(
              "DELETE FROM food_keywords WHERE id=? AND isBuiltIn=0", [.integer(Int64(item.id))])
          }
        }
      }
    } message: { item in
      Text("Remove “\(item.name)” from food detection?")
    }
    .alert("Reclassify Photos", isPresented: $confirmReclassify) {
      Button("Cancel", role: .cancel) {}
      Button("Reclassify") {
        mutate(.reclassify) {
          classified = 0
          defer { classified = nil }
          let (updates, continuation) = AsyncStream.makeStream(
            of: Int.self, bufferingPolicy: .bufferingNewest(1))
          let progress = Task { for await value in updates { classified = value } }
          defer {
            continuation.finish()
            progress.cancel()
          }
          let count = try await Self.reclassify(database: store.database, progress: continuation)
          notice = "Reclassified \(count.formatted()) photos"
        }
      }
    } message: {
      Text(
        "This will re-evaluate \(labeled.formatted()) photos with the current keyword settings. This may take a while."
      )
    }
  }

  private func toggle(_ keyword: Keyword) {
    mutate(.toggle(keyword.id)) {
      try await store.database.write {
        try $0.execute(
          "UPDATE food_keywords SET enabled=? WHERE id=?",
          [.integer(keyword.enabled ? 0 : 1), .integer(Int64(keyword.id))])
      }
    }
  }

  private struct Flow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let width = proposal.width ?? 320
      let (_, height) = positions(width, subviews)
      return CGSize(width: width, height: height)
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      let (points, _) = positions(bounds.width, subviews)
      for (subview, point) in zip(subviews, points) {
        subview.place(
          at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
      }
    }

    private func positions(_ width: CGFloat, _ subviews: Subviews) -> ([CGPoint], CGFloat) {
      var points: [CGPoint] = []
      var x: CGFloat = 0
      var y: CGFloat = 0
      var line: CGFloat = 0
      for subview in subviews {
        let size = subview.sizeThatFits(.unspecified)
        if x > 0, x + size.width > width {
          x = 0
          y += line + 8
          line = 0
        }
        points.append(CGPoint(x: x, y: y))
        x += size.width + 8
        line = max(line, size.height)
      }
      return (points, y + line)
    }
  }

  private func add() {
    let name = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !name.isEmpty else { return }
    guard !keywords.contains(where: { $0.name == name }) else {
      notice = "Keyword already exists"
      return
    }
    mutate(.add) {
      try await store.database.write { db in
        try db.execute(
          "INSERT INTO food_keywords(keyword,enabled,isBuiltIn,createdAt) VALUES(?,1,0,?)",
          [.text(name), .integer(Int64(Date().timeIntervalSince1970 * 1000))])
      }
      newKeyword = ""
    }
  }

  private func mutate(
    _ operation: Operation, _ action: @escaping @MainActor () async throws -> Void
  ) {
    guard operation != .reclassify || !scan.isWorking, operations.insert(operation).inserted else {
      return
    }
    notice = nil
    Task {
      defer { operations.remove(operation) }
      do {
        if operation == .reclassify {
          try await scan.withKeywordChanges(action)
        } else {
          try await store.withDataOperation(action)
        }
        store.changed()

      } catch { notice = error.localizedDescription }
    }
  }

  private func reload() async {
    do {
      keywords = try await store.database.read { db in
        let values = try db.rows(
          "SELECT id,keyword,enabled,isBuiltIn FROM food_keywords ORDER BY enabled DESC, keyword"
        )
        .compactMap { row -> Keyword? in
          guard let id = row.int("id"), let name = row.string("keyword") else { return nil }
          return Keyword(
            id: id, name: name, enabled: row.int("enabled") == 1,
            builtIn: row.int("isBuiltIn") == 1)
        }
        return values
      }
    } catch { notice = error.localizedDescription }
  }

  private static func reclassify(database: PalateDatabase, progress: AsyncStream<Int>.Continuation)
    async throws -> Int
  {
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
          count += 1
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
        }
        progress.yield(count)
      }
      try db.execute(
        "UPDATE visits SET foodProbable=EXISTS(SELECT 1 FROM photos WHERE visitId=visits.id AND foodDetected=1)"
      )
      return count
    }
  }
}
