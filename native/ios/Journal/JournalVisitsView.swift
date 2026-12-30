import SwiftUI

struct JournalVisitsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  private typealias Filter = JournalRead.HistoryFilter
  @AppStorage("visitsFilter") private var filter = Filter.all
  @State private var visits: [JournalVisitSummary] = []
  @State private var counts: [Filter: Int] = [:]
  @State private var pages = JournalPageWindow<Filter>()
  @State private var ahead = JournalPreviewWindow()
  @State private var detail: JournalReviewRoute?
  @State private var rescan = false

  private var request: JournalPageWindow<Filter>.Request {
    pages.request(filter: filter, revision: store.revision)
  }
  private var displayedFilter: Filter { pages.displayed?.filter ?? filter }
  private var more: Bool { visits.count < counts[displayedFilter, default: 0] }

  var body: some View {
    let loadFailed = pages.hasFailed(request)
    let placeholder = displayedFilter != filter && !loadFailed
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
          if counts[.all, default: 0] > 0 {
            PalateFilterPills(
              options: Filter.allCases,
              selection: Binding(
                get: { filter },
                set: { value in
                  proxy.scrollTo("visits.header", anchor: .top)
                  filter = value
                }),
              label: { value in
                "\(value == .food ? "🍽️ Food" : value.rawValue.capitalized) (\(counts[value, default: 0].formatted()))"
              })
          }
          if let n = counts[displayedFilter], n > 0 {
            Text("\(displayedFilter.rawValue.uppercased()) VISITS (\(n.formatted()))")
              .font(.footnote.weight(.semibold)).foregroundStyle(PalateStyle.muted)
              .accessibilityAddTraits(.isHeader)
          }
          if placeholder {
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text("Loading \(filter.rawValue) visits…").font(.footnote).foregroundStyle(
                PalateStyle.secondaryText)
            }
          }
          if loadFailed && !visits.isEmpty && !pages.isAppend(request) {
            VStack(alignment: .leading, spacing: 12) {
              Text("Couldn’t refresh visits. Your previously loaded visits are still shown.").font(
                .subheadline
              ).foregroundStyle(PalateStyle.secondaryText)
              Button("Try again") { Task { await load(request, refresh: true) } }.buttonStyle(
                .bordered)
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
                ahead.update(rows: visits, at: item.index, size: size, preview: \.preview)
              })
            Button {
              detail = .init(item.id)
            } label: {
              JournalVisitRow(visit: item.value)
            }
            .buttonStyle(.plain)
          }.palateCard()
            .journalListCard(bottomSpacing: 24)
            .onAppear { requestNextPage(near: item.index) }
        }
        if visits.isEmpty && loadFailed {
          ContentUnavailableView {
            Text("Couldn’t load visits")
          } description: {
            Text("Try again to load your visit history.")
          } actions: {
            Button("Try again") { Task { await load(request, refresh: true) } }.buttonStyle(
              .borderedProminent)
          }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if pages.displayed == nil || (visits.isEmpty && placeholder) {
          JournalVisitSkeletonCards(count: 4).listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else if more {
          if loadFailed {
            Button("Retry loading visits") {
              Task { await load(request, refresh: pages.displayed == request) }
            }.frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
          } else {
            ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
              .listRowSeparator(.hidden).task(id: pages.displayed) {
                requestNextPage(near: visits.count)
              }
          }
        } else if visits.isEmpty && displayedFilter != .all && counts[.all, default: 0] > 0 {
          ContentUnavailableView {
            Text("No \(displayedFilter.rawValue) visits")
          } description: {
            Text("Choose another filter to see more of your visit history.")
          } actions: {
            Button("Show all visits") { filter = .all }.buttonStyle(.bordered)
          }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if counts[.all, default: 0] == 0 {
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
    .modifier(PhotoPreheatWindow(window: ahead, scope: "journal.visits"))
    .modifier(JournalPageTask(request: { request }) { await load($0) })
    .refreshable { await load(request, refresh: true) }
  }

  private func requestNextPage(near index: Int) {
    guard more else { return }
    pages.advance(near: index, loadedCount: visits.count, request: request)
  }

  private func load(_ key: JournalPageWindow<Filter>.Request, refresh: Bool = false) async {
    guard !Task.isCancelled, key == request, let token = pages.begin(key, refresh: refresh) else {
      return
    }
    let needsCounts = refresh || pages.displayed?.revision != key.revision
    let append = !refresh && pages.isAppend(key)
    let after = append ? visits.last : nil
    let limit = key.count - (append ? visits.count : 0)
    do {
      let (page, stats) = try await store.database.read { db in
        try Task.checkCancellation()
        let counts = needsCounts ? try JournalRead.historyCounts(db) : nil
        let rows = try JournalRead.history(
          db, filter: key.filter, after: after, limit: limit)
        return (rows, counts)
      }
      try Task.checkCancellation()
      guard pages.accepts(token), key == request else { return }
      if append { visits += page } else { visits = page }
      if let stats { counts = stats }
      pages.succeed(key)
    } catch {
      guard !Task.isCancelled, pages.accepts(token), key == request else { return }
      pages.fail(key)
    }
  }
}
