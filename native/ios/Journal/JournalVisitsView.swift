import SwiftUI

struct JournalVisitsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @AppStorage("visitsFilter") private var filter = "all"
  @State private var visits: [JournalVisit] = []
  @State private var counts: [String: Int] = [:]
  @State private var more = false
  @State private var ahead = JournalPreviewWindow()
  @State private var loaded = false
  @State private var displayed = [String]()
  @State private var detail: JournalReviewRoute?
  @State private var rescan = false
  @State private var loadFailed = false
  @State private var pageFailed = false
  @State private var readID = 0
  private var placeholder: Bool { loaded && displayedFilter != filter && !loadFailed }
  private var request: [String] { [filter, String(store.revision)] }
  private var displayedFilter: String { displayed.first ?? filter }

  var body: some View {
    ScrollViewReader { proxy in
      List {
        VStack(alignment: .leading, spacing: 24) {
          HStack(spacing: 12) {
            Button {
              dismiss()
            } label: {
              Image(systemName: "chevron.left").font(.title3.weight(.semibold)).foregroundStyle(
                .orange
              )
              .frame(width: 24, height: 40)
            }.buttonStyle(.plain).accessibilityLabel("Go back")
            Text("All Visits").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          }
          if counts["all", default: 0] > 0 {
            let options = ["all", "confirmed", "pending", "rejected", "food"]
            PalateFilterPills(
              options: options,
              selection: Binding(
                get: { displayedFilter },
                set: { value in
                  proxy.scrollTo("visits.header", anchor: .top)
                  filter = value
                }),
              label: { value in
                "\(value == "food" ? "🍽️ Food" : value.capitalized) (\(counts[value, default: 0].formatted()))"
              })
          }
          if let n = counts[displayedFilter], n > 0 {
            Text("\(displayedFilter.uppercased()) VISITS (\(n.formatted()))")
              .font(.footnote.weight(.semibold)).foregroundStyle(PalateStyle.muted)
              .accessibilityAddTraits(.isHeader)
          }
          if placeholder {
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text("Loading \(filter) visits…").font(.footnote).foregroundStyle(
                PalateStyle.secondaryText)
            }
          }
          if loadFailed && !visits.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
              Text("Couldn’t refresh visits. Your previously loaded visits are still shown.").font(
                .subheadline
              ).foregroundStyle(PalateStyle.secondaryText)
              Button("Try again") { Task { await load(append: false) } }.buttonStyle(.bordered)
            }
          }
        }.padding(.top, 16).id("visits.header")
          .listRowInsets(.init(top: 0, leading: 16, bottom: 24, trailing: 16))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
        ForEach(JournalIndexedRows(values: visits)) { item in
          VStack(alignment: .leading, spacing: 0) {
            JournalPhotoStrip(
              ids: item.value.preview, height: 160, cornerRadius: 0, spacing: 0,
              openPhoto: { detail = .init(item.id, asset: $0) },
              visible: { size in
                ahead = JournalPreviewWindow(
                  rows: visits, after: item.index, count: item.value.preview.count, size: size,
                  preview: \.preview)
              })
            Button {
              detail = .init(item.id)
            } label: {
              JournalVisitRow(visit: item.value)
            }
            .buttonStyle(.plain)
          }.palateCard()
            .listRowInsets(.init(top: 0, leading: 16, bottom: 24, trailing: 16)).listRowSeparator(
              .hidden
            ).listRowBackground(Color.clear)
        }
        if visits.isEmpty && loadFailed {
          ContentUnavailableView {
            Text("Couldn’t load visits")
          } description: {
            Text("Try again to load your visit history.")
          } actions: {
            Button("Try again") { Task { await load(append: false) } }.buttonStyle(
              .borderedProminent)
          }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if !loaded || (visits.isEmpty && placeholder) {
          JournalVisitSkeletonCards(count: 4).listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else if more && !pageFailed {
          ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(
            .hidden
          )
          .task(id: visits.last?.id) { await load(append: true) }
        } else if visits.isEmpty && displayedFilter != "all" && counts["all", default: 0] > 0 {
          ContentUnavailableView {
            Text("No \(displayedFilter) visits")
          } description: {
            Text("Choose another filter to see more of your visit history.")
          } actions: {
            Button("Show all visits") { filter = "all" }.buttonStyle(.bordered)
          }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if counts["all", default: 0] == 0 {
          ContentUnavailableView {
            Label("No Visits Found", systemImage: "photo.stack")
          } description: {
            Text(
              "Scan your camera roll from the Restaurants tab to find photos taken at restaurants and organize them by visit."
            )
          } actions: {
            if !scan.isWorking {
              Button("Scan Photos") { rescan = true }.buttonStyle(.borderedProminent)
            }
          }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
      }.listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 0)
    }
    .toolbar(.hidden, for: .navigationBar, .tabBar)
    .navigationDestination(item: $detail) { JournalVisitView(id: $0.id, initialAssetID: $0.asset) }
    .navigationDestination(isPresented: $rescan) { PhotoScanView() }
    .modifier(
      PhotoPreheatWindow(assetIDs: ahead.ids, thumbnailSize: ahead.size, scope: "journal.visits")
    )
    .task(id: request) { await load(append: false) }.refreshable { await load(append: false) }
    .overlay(alignment: .bottom) {
      if pageFailed && !visits.isEmpty {
        HStack {
          Text("Couldn’t load more visits.").font(.subheadline)
          Spacer()
          Button("Try again") { Task { await load(append: true) } }.buttonStyle(.bordered)
        }.padding(12).palateCard().padding(16)
      }
    }
  }

  private func load(append: Bool) async {
    let (key, mode, after) = (request, filter.capitalized, append ? visits.last : nil)
    if append && displayed != key { return }
    if !append { readID += 1 }
    let token = readID
    do {
      let (page, stats, hasMore) = try await store.database.read { db in
        var counts = [String: Int]()
        if !append {
          for row in try db.rows(
            "SELECT status,count(*) n,sum(foodProbable) food FROM visits GROUP BY status")
          {
            counts[row.string("status") ?? ""] = row.int("n") ?? 0
            counts["all", default: 0] += row.int("n") ?? 0
            counts["food", default: 0] += row.int("food") ?? 0
          }
        }
        let rows = try JournalRead.visits(db, filter: mode, after: after, limit: 65)
        return (Array(rows.prefix(64)), counts, rows.count > 64)
      }
      try Task.checkCancellation()
      guard token == readID, key == request, !append || visits.last?.id == after?.id else { return }
      if append {
        visits += page
      } else {
        visits = page
        counts = stats
        displayed = key
      }
      loadFailed = false
      pageFailed = false
      loaded = true
      more = hasMore
    } catch {
      guard !Task.isCancelled, token == readID, key == request else { return }
      if append { pageFailed = true } else { loadFailed = true }
    }
  }
}
