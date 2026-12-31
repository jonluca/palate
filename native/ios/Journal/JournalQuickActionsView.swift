import SwiftUI

struct JournalQuickActionsView: View {
  @Environment(PalateStore.self) private var store
  @Environment(JournalToastCenter.self) private var toasts
  private typealias Entry = JournalReviewManifest.Entry
  @State private var snapshot: Snapshot?
  @State private var selected = LabelSelection()
  @State private var threshold = 2
  @State private var confirmation: Confirmation?
  @State private var busy = false
  @State private var error: String?

  // Count once on the database actor. Keep only the visible preview until
  // the user chooses which action to confirm.
  private struct Snapshot: Sendable {
    static let thresholds = [2, 3, 5, 10, 20]
    let entries: [Entry]
    let labels: [String: Set<String>]
    let order: [String]
    private(set) var preview: [Entry] = []
    private(set) var exact = 0, nonfood = 0, unmatched = 0
    private(set) var below: [Int: Int] = [:]

    init(_ data: (entries: [Entry], labels: [String: Set<String>], order: [String])) {
      (entries, labels, order) = data
      for entry in entries {
        if entry.matchedRestaurant != nil {
          exact += 1
          if preview.count < 3 { preview.append(entry) }
        }
        if !entry.food { nonfood += 1 }
        if !entry.matched { unmatched += 1 }
        for n in Self.thresholds where entry.photoCount < n { below[n, default: 0] += 1 }
      }
    }
  }

  private struct LabelSelection {
    let names: Set<String>
    let ids: Set<String>

    init(_ names: Set<String> = [], in labels: [String: Set<String>] = [:]) {
      self.names = names.intersection(labels.keys)
      ids = self.names.reduce(into: Set<String>()) { $0.formUnion(labels[$1] ?? []) }
    }
  }

  private struct Confirmation {
    let action: BulkAction
    let records: [Entry]
    let message, success: String
  }

  private enum BulkAction: String {
    case approve = "Auto-Approve Calendar Matches"
    case threshold = "Ignore Visits"
    case nonfood = "Skip Non-Food Visits"
    case unmatched = "Skip Unmatched Visits"
    case labels = "Skip Visits by Food Label"
    case all = "Skip All Pending Visits"
    var button: String {
      self == .approve ? "Approve All" : self == .all ? "Skip All" : "Skip Visits"
    }
  }

  var body: some View {
    let entries = snapshot?.entries ?? []
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Quick Actions").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Text("Bulk operations to speed up your review process").foregroundStyle(PalateStyle.secondaryText)
        }
        title(snapshot?.entries.count.formatted() ?? "…", "Pending visits to review", "list.bullet.clipboard", .blue)
          .frame(maxWidth: .infinity, alignment: .leading).padding(16).palateCard()
        if let snapshot, snapshot.exact > 0 {
          section("Auto-Approve") {
            title(
              "Exact Calendar Matches", "Calendar event names exactly match Michelin restaurants",
              "checkmark.circle.fill", .green)
            VStack(alignment: .leading, spacing: 8) {
              ForEach(snapshot.preview) { match in
                Label(match.exact?.name ?? "", systemImage: "calendar").lineLimit(1).font(.caption)
                  .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                  .background(.white.opacity(0.05), in: .rect(cornerRadius: 8))
              }
              if snapshot.exact > 3 {
                Text("+\(snapshot.exact - 3) more \(snapshot.exact == 4 ? "match" : "matches")")
                  .font(.caption2).foregroundStyle(PalateStyle.muted)
              }
            }
            actionRow(.approve, count: snapshot.exact, caption: "Ready to auto-approve")
          }
        }
        section("Filter by Photo Count") {
          title(
            "Skip Low-Photo Visits", "Mark low-photo visits as rejected", "photo.stack", .orange)
          VStack(alignment: .leading, spacing: 8) {
            Text("Minimum photos required:").font(.caption).foregroundStyle(PalateStyle.muted)
            PalateWrapLayout {
              ForEach(Snapshot.thresholds, id: \.self) { n in
                PalateFilterButton(title: n.formatted(), selected: threshold == n, tint: .orange) { threshold = n }
                  .disabled(snapshot?.below[n] == nil)
              }
            }.sensoryFeedback(.selection, trigger: threshold)
          }
          actionRow(
            .threshold, count: snapshot?.below[threshold] ?? 0,
            caption: "With fewer than \(threshold) photos")
        }
        section("Filter by Content") {
          title(
            "Skip Non-Food Visits", "Ignore visits without detected food photos", "fork.knife",
            .red)
          actionRow(
            .nonfood, count: snapshot?.nonfood ?? 0, caption: "No food detected in photos")
        }
        section(nil) {
          title(
            "Skip Non-Michelin Visits", "Ignore visits without a Michelin restaurant match", "star",
            .pink)
          actionRow(
            .unmatched, count: snapshot?.unmatched ?? 0,
            caption: "No Michelin restaurant nearby")
        }
        if let snapshot, !snapshot.labels.isEmpty {
          let labels = snapshot.labels
          section("Filter by Food Label") {
            title(
              "Skip by Detected Food", "Ignore visits with specific food types detected",
              "tag.fill", .mint)
            VStack(alignment: .leading, spacing: 8) {
              Text("Select food labels to skip:").font(.caption).foregroundStyle(PalateStyle.muted)
              PalateWrapLayout(spacing: 6, fillWidth: false) {
                ForEach(snapshot.order, id: \.self) { label in
                  PalateFilterButton(
                    title: "\(label) (\(labels[label]?.count ?? 0))", selected: selected.names.contains(label), tint: .mint
                  ) { selected = LabelSelection(selected.names.symmetricDifference([label]), in: labels) }
                }
              }.sensoryFeedback(.selection, trigger: selected.names)
            }
            actionRow(
              .labels, count: selected.ids.count,
              caption: selected.names.isEmpty
                ? "Select labels above"
                : "With \(JournalStats.countLabel(selected.names.count, "label", "labels")) selected")
          }
        }
        section("Danger Zone") {
          title("Skip All Pending", "Clear your entire pending queue at once", "trash", .red)
          Button { confirm(.all) } label: {
            Text("Skip All \(entries.count.formatted()) Visits").font(.subheadline.bold())
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity, minHeight: 44).background(
                .red, in: .rect(cornerRadius: 12))
          }.buttonStyle(.plain).disabled(entries.isEmpty).opacity(entries.isEmpty ? 0.4 : 1)
        }
        Label(
          "Tip: These actions mark visits as rejected. You can still review them from the Rejected filter in All Visits.",
          systemImage: "lightbulb.fill"
        )
        .font(.footnote).foregroundStyle(.blue).padding(16).background(
          .blue.opacity(0.12), in: .rect(cornerRadius: 12))
      }.padding(16).disabled(busy)
    }.navigationTitle("Quick Actions").navigationBarTitleDisplayMode(.inline).toolbar(
      .hidden, for: .tabBar
    )
    .task(id: store.revision) {
      do {
        let data = try await store.database.read { try Snapshot(JournalReviewManifest.quickActions($0)) }
        try Task.checkCancellation()
        snapshot = data
        selected = LabelSelection(selected.names, in: data.labels)
      } catch {
        guard !Task.isCancelled else { return }
        snapshot = snapshot ?? Snapshot(([], [:], []))
        self.error = error.localizedDescription
      }
    }
    .alert(
      confirmation?.action.rawValue ?? "",
      isPresented: $confirmation.isPresent(),
      presenting: confirmation
    ) { request in
      Button("Cancel", role: .cancel) {}
      Button(request.action.button, role: request.action == .approve ? nil : .destructive) {
        apply(request)
      }
    } message: { Text($0.message) }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func section<Content: View>(_ name: String?, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 10) {
      if let name {
        Text(name.uppercased()).font(.footnote.weight(.semibold)).foregroundStyle(PalateStyle.muted)
          .accessibilityAddTraits(.isHeader)
      }
      VStack(alignment: .leading, spacing: 16, content: content).padding(16).frame(
        maxWidth: .infinity, alignment: .leading
      ).palateCard()
    }
  }

  private func title(_ name: String, _ description: String, _ symbol: String, _ color: Color) -> some View {
    HStack(spacing: 12) {
      Image(systemName: symbol).font(.title3).foregroundStyle(color).frame(width: 40, height: 40)
        .background(color.opacity(0.14), in: .circle)
      VStack(alignment: .leading, spacing: 3) {
        Text(name).font(.subheadline.weight(.medium))
        Text(description).font(.footnote).foregroundStyle(PalateStyle.secondaryText)
      }
    }
  }

  private func actionRow(
    _ choice: BulkAction, count: Int, caption: String
  ) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 3) {
        Text(JournalStats.visitCount(count)).font(.subheadline.weight(.medium))
        Text(caption).font(.caption2).foregroundStyle(PalateStyle.muted)
      }
      Spacer()
      Button { confirm(choice) } label: {
        Text(choice == .approve ? "Approve All" : "Skip").font(.subheadline.weight(.medium))
          .padding(.horizontal, 12).padding(.vertical, 8)
          .background(
            choice == .approve ? Color.green : PalateStyle.surface, in: .rect(cornerRadius: 9))
      }.buttonStyle(.plain).disabled(count == 0).opacity(count == 0 ? 0.4 : 1)
    }.padding(12).background(.black.opacity(0.45), in: .rect(cornerRadius: 12))
  }

  private func confirm(_ choice: BulkAction) {
    guard let entries = snapshot?.entries else { return }
    let threshold = threshold, ids = selected.ids
    let records = switch choice {
    case .approve: entries.filter { $0.matchedRestaurant != nil }
    case .threshold: entries.filter { $0.photoCount < threshold }
    case .nonfood: entries.filter { !$0.food }
    case .unmatched: entries.filter { !$0.matched }
    case .labels: entries.filter { ids.contains($0.id) }
    case .all: entries
    }
    guard !records.isEmpty else { return }
    let n = JournalStats.visitCount(records.count)
    let count = records.count.formatted()
    let noun = records.count == 1 ? "visit" : "visits"
    let (message, success) = switch choice {
    case .approve:
      ("confirm \(n) where the calendar event name matches a Michelin restaurant", "Confirmed \(n).")
    case .threshold:
      ("skip \(n) with fewer than \(threshold) photos", "Skipped \(n).")
    case .nonfood:
      ("skip \(n) that don't appear to contain food photos", "Skipped \(count) non-food \(noun).")
    case .unmatched:
      ("skip \(n) that don't have a Michelin restaurant match", "Skipped \(count) unmatched \(noun).")
    case .labels:
      ("skip \(n) containing photos labeled: \(selected.names.sorted().joined(separator: ", "))", "Skipped \(n).")
    case .all:
      ("skip all \(n) in your pending queue", "Skipped all \(count) pending visits.")
    }
    confirmation = Confirmation(action: choice, records: records,
      message: "This will \(message). This action cannot be undone.", success: success)
  }

  private func apply(_ request: Confirmation) {
    let records = request.records, choice = request.action
    guard !busy, !records.isEmpty else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.database.write { db in
          if choice == .approve {
            try JournalReviewManifest.approve(db, records: records)
          } else {
            try db.execute(
              "UPDATE visits SET status='rejected',updatedAt=? WHERE status='pending' AND id IN (SELECT value FROM json_each(?))",
              [JournalWrite.now, .json(records.map(\.id))])
            guard db.changes == records.count else {
              throw StorageError("The pending visits changed. Review them again.")
            }
          }
        }
        if choice == .labels { selected = LabelSelection() }
        toasts.show(request.success)
        store.changed()
      } catch {
        toasts.show(
          choice == .approve
            ? "Failed to confirm visits. Please try again."
            : "Failed to skip visits. Please try again.", failed: true)
      }
    }
  }
}
