import SwiftUI

struct JournalQuickActionsView: View {
  @Environment(PalateStore.self) private var store
  @State private var entries: [JournalReviewManifest.Entry] = []
  @State private var labels: [String: Set<String>] = [:]
  @State private var orderedLabels: [String] = []
  @State private var selected = [String]()
  @State private var threshold = 2
  @State private var action: BulkAction?
  @State private var targets: [JournalReviewManifest.Entry] = []
  @State private var busy = false
  @State private var loading = true
  @Environment(JournalToastCenter.self) private var toasts
  @State private var error: String?

  private enum BulkAction: String, Identifiable {
    case approve = "Auto-Approve Calendar Matches"
    case threshold = "Ignore Visits"
    case
      nonfood = "Skip Non-Food Visits"
    case unmatched = "Skip Unmatched Visits"
    case
      labels = "Skip Visits by Food Label"
    case all = "Skip All Pending Visits"
    var id: Self { self }
    var button: String {
      self == .approve ? "Approve All" : self == .all ? "Skip All" : "Skip Visits"
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Quick Actions").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Text("Bulk operations to speed up your review process").foregroundStyle(
            PalateStyle.secondaryText)
        }
        HStack(spacing: 16) {
          icon("list.bullet.clipboard", .blue)
          VStack(alignment: .leading) {
            Text(loading ? "…" : entries.count.formatted()).font(.title3.bold())
            Text("Pending visits to review").font(.footnote).foregroundStyle(
              PalateStyle.secondaryText)
          }
          Spacer()
        }.padding(16).palateCard()
        let exact = entries.filter { $0.exact != nil }
        if !exact.isEmpty {
          section("Auto-Approve") {
            title(
              "Exact Calendar Matches", "Calendar event names exactly match Michelin restaurants",
              "checkmark.circle.fill", .green)
            VStack(alignment: .leading, spacing: 8) {
              ForEach(exact.prefix(3)) { match in
                HStack {
                  Image(systemName: "calendar").foregroundStyle(.green)
                  Text(match.exact?.name ?? "").lineLimit(1)
                  Spacer()
                }
                .font(.caption).padding(8).background(
                  .white.opacity(0.05), in: .rect(cornerRadius: 8))
              }
              if exact.count > 3 {
                Text("+\(exact.count - 3) more \(exact.count == 4 ? "match" : "matches")").font(
                  .caption2
                ).foregroundStyle(PalateStyle.muted)
              }
            }
            actionRow(.approve, records: exact, caption: "Ready to auto-approve")
          }
        }
        section("Filter by Photo Count") {
          title(
            "Skip Low-Photo Visits", "Mark low-photo visits as rejected", "photo.stack", .orange)
          VStack(alignment: .leading, spacing: 8) {
            Text("Minimum photos required:").font(.caption).foregroundStyle(PalateStyle.muted)
            HStack(spacing: 8) {
              ForEach([2, 3, 5, 10, 20], id: \.self) { n in
                let available = entries.contains { $0.photoCount < n }
                Button {
                  UISelectionFeedbackGenerator().selectionChanged()
                  threshold = n
                } label: {
                  Text(n.formatted()).font(.subheadline.bold()).frame(
                    maxWidth: .infinity, minHeight: 38
                  )
                  .foregroundStyle(threshold == n ? Color.black : Color.primary)
                  .background(
                    threshold == n ? Color.orange : Color.white.opacity(0.05),
                    in: .rect(cornerRadius: 10))
                }.buttonStyle(.plain).disabled(!available).opacity(
                  available || threshold == n ? 1 : 0.3
                )
                .accessibilityAddTraits(threshold == n ? .isSelected : [])
              }
            }
          }
          actionRow(
            .threshold, records: entries.filter { $0.photoCount < threshold },
            caption: "With fewer than \(threshold) photos")
        }
        section("Filter by Content") {
          title(
            "Skip Non-Food Visits", "Ignore visits without detected food photos", "fork.knife",
            .red)
          actionRow(
            .nonfood, records: entries.filter { !$0.food }, caption: "No food detected in photos")
        }
        section(nil) {
          title(
            "Skip Non-Michelin Visits", "Ignore visits without a Michelin restaurant match", "star",
            .pink)
          actionRow(
            .unmatched, records: entries.filter { !$0.primary && $0.suggestionCount == 0 },
            caption: "No Michelin restaurant nearby")
        }
        if !labels.isEmpty {
          section("Filter by Food Label") {
            title(
              "Skip by Detected Food", "Ignore visits with specific food types detected",
              "tag.fill", .mint)
            VStack(alignment: .leading, spacing: 8) {
              Text("Select food labels to skip:").font(.caption).foregroundStyle(PalateStyle.muted)
              ReviewLabelLayout {
                ForEach(orderedLabels, id: \.self) { label in
                  let active = selected.contains(label)
                  Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    if active { selected.removeAll { $0 == label } } else { selected.append(label) }
                  } label: {
                    Text("\(label) (\(labels[label]?.count ?? 0))").font(.caption.weight(.medium))
                      .padding(.horizontal, 10).padding(.vertical, 6)
                      .foregroundStyle(active ? Color.black : Color.primary)
                      .background(active ? Color.mint : Color.white.opacity(0.1), in: .capsule)
                  }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
              }
            }
            let ids = selected.reduce(into: Set<String>()) { $0.formUnion(labels[$1] ?? []) }
            actionRow(
              .labels, records: entries.filter { ids.contains($0.id) },
              caption: selected.isEmpty
                ? "Select labels above"
                : "With \(selected.count) \(selected.count == 1 ? "label" : "labels") selected")
          }
        }
        section("Danger Zone") {
          title("Skip All Pending", "Clear your entire pending queue at once", "trash", .red)
          Button {
            targets = entries
            action = .all
          } label: {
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
        let (rows, counts, labelOrder) = try await store.database.read { db in
          try JournalReviewManifest.quickActions(db)
        }
        try Task.checkCancellation()
        entries = rows
        labels = counts
        orderedLabels = labelOrder
        loading = false
      } catch {
        if !Task.isCancelled {
          self.error = error.localizedDescription
          loading = false
        }
      }
    }
    .alert(
      action?.rawValue ?? "",
      isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
      presenting: action
    ) { choice in
      Button("Cancel", role: .cancel) {}
      Button(choice.button, role: choice == .approve ? nil : .destructive) {
        apply(choice, records: targets)
      }
    } message: { choice in
      Text(explanation(choice))
    }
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

  private func icon(_ symbol: String, _ color: Color) -> some View {
    Image(systemName: symbol).font(.title3).foregroundStyle(color).frame(width: 40, height: 40)
      .background(color.opacity(0.14), in: .circle)
  }

  private func title(_ name: String, _ description: String, _ symbol: String, _ color: Color)
    -> some View
  {
    HStack(spacing: 12) {
      icon(symbol, color)
      VStack(alignment: .leading, spacing: 3) {
        Text(name).font(.subheadline.weight(.medium))
        Text(description).font(.footnote).foregroundStyle(PalateStyle.secondaryText)
      }
    }
  }

  private func actionRow(
    _ choice: BulkAction, records: [JournalReviewManifest.Entry], caption: String
  ) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 3) {
        Text(count(records.count)).font(.subheadline.weight(.medium))
        Text(caption).font(.caption2).foregroundStyle(PalateStyle.muted)
      }
      Spacer()
      Button {
        targets = records
        action = choice
      } label: {
        Text(choice == .approve ? "Approve All" : "Skip").font(.subheadline.weight(.medium))
          .padding(.horizontal, 12).padding(.vertical, 8)
          .background(
            choice == .approve ? Color.green : PalateStyle.surface, in: .rect(cornerRadius: 9))
      }.buttonStyle(.plain).disabled(records.isEmpty).opacity(records.isEmpty ? 0.4 : 1)
    }.padding(12).background(.black.opacity(0.45), in: .rect(cornerRadius: 12))
  }

  private func count(_ n: Int) -> String { "\(n.formatted()) \(n == 1 ? "visit" : "visits")" }
  private func explanation(_ choice: BulkAction) -> String {
    let n = count(targets.count)
    let text: String
    switch choice {
    case .approve:
      text = "This will confirm \(n) where the calendar event name matches a Michelin restaurant."
    case .threshold: text = "This will skip \(n) with fewer than \(threshold) photos."
    case .nonfood: text = "This will skip \(n) that don't appear to contain food photos."
    case .unmatched: text = "This will skip \(n) that don't have a Michelin restaurant match."
    case .labels:
      text =
        "This will skip \(n) containing photos labeled: \(selected.joined(separator: ", "))."
    case .all:
      text =
        "This will skip ALL \(targets.count.formatted()) pending \(targets.count == 1 ? "visit" : "visits")."
    }
    return text + " This action cannot be undone."
  }

  private func apply(_ choice: BulkAction, records: [JournalReviewManifest.Entry]) {
    guard !busy, !records.isEmpty else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.database.write { db in
          if choice == .approve {
            try JournalReviewManifest.approve(db, records: records)
          } else {
            let json = String(decoding: try JSONEncoder().encode(records.map(\.id)), as: UTF8.self)
            try db.execute(
              "UPDATE visits SET status='rejected',updatedAt=? WHERE status='pending' AND id IN (SELECT value FROM json_each(?))",
              [JournalWrite.now, .text(json)])
          }
        }
        if choice == .labels { selected.removeAll() }
        let n = records.count.formatted()
        let noun = records.count == 1 ? "visit" : "visits"
        let message: String
        switch choice {
        case .approve: message = "Confirmed \(n) \(noun)."
        case .nonfood: message = "Skipped \(n) non-food \(noun)."
        case .unmatched: message = "Skipped \(n) unmatched \(noun)."
        case .all: message = "Skipped all \(n) pending visits."
        case .labels, .threshold: message = "Skipped \(n) \(noun)."
        }
        toasts.show(message)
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

private struct ReviewLabelLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(width: proposal.width ?? .infinity, subviews: subviews, origin: nil)
  }
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    _ = arrange(width: bounds.width, subviews: subviews, origin: bounds.origin)
  }
  private func arrange(width: CGFloat, subviews: Subviews, origin: CGPoint?) -> CGSize {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var height: CGFloat = 0
    var used: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        y += height + 6
        x = 0
        height = 0
      }
      if let origin {
        subview.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: .init(size))
      }
      used = max(used, x + size.width)
      x += size.width + 6
      height = max(height, size.height)
    }
    return CGSize(width: used, height: y + height)
  }
}
