import SwiftUI
import os

struct JournalHomeView: View {
  private struct Filter: Equatable, Sendable {
    var query = ""
    var sort = JournalRead.Sort.recent
    var stars = JournalRead.Stars.all
    var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var searchGuide: Bool { stars == .all && !term.isEmpty }
    var summary: String {
      [stars == .all ? nil : stars.rawValue, sort == .recent ? nil : Self.label(sort)]
        .compactMap { $0 }.joined(separator: " · ")
    }
    static func label(_ sort: JournalRead.Sort) -> String { sort == .name ? "A-Z" : sort.rawValue }
    var noMatches: (message: String, action: String)? {
      if searchGuide { return ("No restaurants match \"\(term)\".", "Clear search") }
      guard stars != .all else { return nil }
      return term.isEmpty
        ? ("No saved restaurants match this filter.", "Clear filter")
        : ("No saved restaurants match \"\(term)\" with this filter.", "Clear search and filter")
    }
  }

  private enum Destination: Hashable { case map, restaurant(String) }
  private typealias Pages = JournalPageWindow<Filter>
  @Environment(JournalSession.self) private var session
  @Environment(PalateStore.self) private var store
  @FocusState private var focused: Bool
  @State private var filter = Filter()
  @State private var filters = false
  @State private var visited: [JournalPlace]
  @State private var guide: Result<JournalRead.GuideSearchPage?, Error> = .success(nil)
  @State private var pages = Pages()
  @State private var ahead = JournalPreviewWindow()
  @State private var destination: Destination?
  @State private var ready: Bool
  private let onReview: () -> Void
  private var request: Pages.Request { pages.request(filter: filter, revision: store.revision) }
  private var more: Bool { visited.count < (visited.first?.matchCount ?? 0) }

  init(initialPage: [JournalPlace]?, onReview: @escaping () -> Void) {
    self.onReview = onReview
    _visited = State(initialValue: initialPage ?? [])
    _ready = State(initialValue: initialPage != nil)
  }

  var body: some View {
    let matches = (try? guide.get())?.results ?? []
    let failed = pages.hasFailed(request)
    let searching = filter.searchGuide && pages.displayed?.filter != filter
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top) {
          Text("Restaurant Visits").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Spacer()
          control("map", label: "Open restaurant map", tint: PalateStyle.blue) { destination = .map }
        }
        PhotoRefreshIndicator()
        searchBar
        if failed {
          retry("Couldn't load your saved restaurants.")
        } else if case .failure = guide {
          retry("Couldn't search the Michelin Guide.")
        } else if searching {
          ProgressView("Searching the Michelin Guide…").controlSize(.small).font(.footnote)
        }
        if let first = visited.first {
          heading("My Restaurants (\(first.matchCount))").padding(.top, 4)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(16).buttonStyle(.plain)
      ScrollViewReader { scroller in
        List {
          ForEach(JournalIndexedRows(values: visited)) { item in
            card(item.value, .saved { size in
              ahead.update(rows: visited, at: item.index, size: size, preview: \.preview)
            }).onAppear { requestNextPage(near: item.index) }
          }
          if more {
            if failed {
              Button("Retry loading restaurants") {
                Task { await load(request, refresh: pages.displayed == request) }
              }.frame(maxWidth: .infinity)
            } else {
              ProgressView().frame(maxWidth: .infinity)
                .task(id: pages.displayed) { requestNextPage(near: visited.count) }
            }
          }
          if !matches.isEmpty {
            heading("Michelin Guide (\(matches.count))").id("guide.header").journalListCard(bottomSpacing: 8)
            ForEach(matches) { place in card(place, .guide) }
          } else if !ready && !failed {
            ProgressView("Loading restaurants…").frame(maxWidth: .infinity).journalListCard()
          } else if visited.isEmpty && !searching && !failed, case .success = guide {
            emptyState.listRowSeparator(.hidden).listRowBackground(Color.clear)
          }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 0)
        .refreshable { await load(request, refresh: true) }
        .onChange(of: pages.displayed?.filter) { before, _ in
          guard before != nil else { return }
          scroller.scrollTo(visited.first?.id ?? "guide.header", anchor: .top)
        }
      }
    }
    .background(Color.black)
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(item: $destination) { item in
      switch item {
      case .map: JournalMapView()
      case .restaurant(let id): JournalRestaurantView(id: id)
      }
    }
    .modifier(PhotoPreheatWindow(window: ahead, scope: "journal.home"))
    .modifier(JournalPageTask(request: { request }) { key in
      if session.consumeInitialPage(), ready, key.filter == Filter(), key.revision == 0 {
        pages.succeed(key)
      } else {
        await load(key)
      }
    })
  }

  @ViewBuilder private var searchBar: some View {
    let summary = filter.summary
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(PalateStyle.muted)
        TextField("Search restaurants...", text: $filter.query).accessibilityLabel("Search restaurants")
          .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
          .submitLabel(.search).onSubmit { focused = false }
          .onChange(of: focused) { if focused { filters = false } }
        if !filter.query.isEmpty {
          Button("Clear restaurant search", systemImage: "xmark.circle.fill") { filter.query = "" }
            .labelStyle(.iconOnly).foregroundStyle(PalateStyle.muted)
        }
      }.font(.callout).padding(.horizontal, 12).frame(minHeight: 44)
        .background(PalateStyle.surface.opacity(0.7), in: .rect(cornerRadius: 16))
      let active = filters || !summary.isEmpty
      control(filters ? "chevron.up" : "chevron.down", label: "Sort and filter restaurants",
              tint: active ? PalateStyle.blue : PalateStyle.muted, active: active) {
        focused = false
        filters.toggle()
      }
    }
    if !summary.isEmpty {
      HStack {
        Text(summary).font(.footnote).foregroundStyle(PalateStyle.secondaryText)
        Spacer()
        Button("Reset") { filter = Filter(query: filter.query) }
          .font(.subheadline.weight(.medium)).foregroundStyle(PalateStyle.blue)
          .frame(minHeight: 44).accessibilityLabel("Reset restaurant sort and filters")
      }
    }
    if filters {
      PalateFilterPills(options: JournalRead.Sort.allCases, selection: $filter.sort, label: Filter.label)
      PalateFilterPills(options: JournalRead.Stars.allCases, selection: $filter.stars) { $0.rawValue }
    }
  }

  @ViewBuilder private var emptyState: some View {
    if let empty = filter.noMatches {
      ContentUnavailableView {
        Label(empty.message, systemImage: "magnifyingglass")
      } actions: {
        Button(empty.action) { filter = Filter(sort: filter.sort) }.buttonStyle(.bordered)
      }
    } else {
      ContentUnavailableView {
        Label("No Restaurants Yet", systemImage: "fork.knife")
      } description: {
        Text("Scan your camera roll to discover photos from restaurant visits, then confirm them to build your dining history.")
      } actions: {
        Button("Start Review", action: onReview).buttonStyle(.borderedProminent)
      }
    }
  }

  private func retry(_ message: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(message)
      Button("Try again") { Task { await load(request, refresh: true) } }.buttonStyle(.bordered)
    }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(12)
      .background(PalateStyle.surface.opacity(0.7), in: .rect(cornerRadius: 16))
  }

  private func control(
    _ icon: String, label: String, tint: Color, active: Bool = false, action: @escaping () -> Void
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: 16)
    return Button(label, systemImage: icon, action: action).labelStyle(.iconOnly)
      .foregroundStyle(tint).frame(width: 44, height: 44)
      .background(active ? PalateStyle.blue.opacity(0.15) : PalateStyle.surface.opacity(0.7), in: shape)
      .overlay { shape.strokeBorder(active ? PalateStyle.blue.opacity(0.25) : PalateStyle.border) }
  }

  private func heading(_ title: String) -> some View {
    Text(title.uppercased()).font(.footnote.weight(.semibold)).tracking(0.4)
      .foregroundStyle(PalateStyle.muted).accessibilityAddTraits(.isHeader).padding(.leading, 4)
  }
  private func card(_ place: JournalPlace, _ kind: JournalHomeCard.Kind) -> some View {
    Button { destination = .restaurant(place.id) } label: {
      JournalHomeCard(place: place, kind: kind)
    }.buttonStyle(.plain).accessibilityAddTraits(.isLink).journalListCard()
  }
  private func requestNextPage(near index: Int) {
    guard more else { return }
    pages.advance(near: index, loadedCount: visited.count, request: request)
  }

  private func load(_ key: Pages.Request, refresh: Bool = false) async {
    await pages.load(key, current: request, refresh: refresh) { append in
      let offset = append ? visited.count : 0
      let filter = key.filter
      let previous = refresh ? nil : (try? guide.get())
      let state = store.signposter.beginInterval("Restaurant page", id: store.signposter.makeSignpostID())
      defer { store.signposter.endInterval("Restaurant page", state) }
      return try await store.database.read { db in
        try Task.checkCancellation()
        let rows = try JournalRead.home(db, query: filter.term, sort: filter.sort, stars: filter.stars,
                                        offset: offset, limit: key.count - offset)
        try Task.checkCancellation()
        let matches = Result<JournalRead.GuideSearchPage?, Error> {
          guard !append, filter.searchGuide else { return nil }
          let results = try JournalRead.search(db, filter.term, revision: key.revision, previous: previous)
          return .init(revision: key.revision, query: filter.term, results: results)
        }
        return (rows, matches)
      }
    } apply: { page, append in
      if append {
        visited += page.0
      } else {
        (visited, guide) = page
      }
      ready = true
    }
  }
}
