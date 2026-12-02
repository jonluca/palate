import SwiftUI
import os

struct JournalHomeView: View {
  @Environment(JournalSession.self) private var session
  var onReview: (() -> Void)? = nil
  @Environment(PalateStore.self) private var store
  @FocusState private var focused: Bool
  @State private var query = ""
  @State private var sort = "Recent"
  @State private var stars = "All"
  @State private var filters = false
  @State private var visited: [JournalPlace] = []
  @State private var guide: [JournalPlace] = []
  private struct Filter: Equatable {
    var query = "", sort = "Recent", stars = "All"
  }
  private struct PageRequest: Equatable {
    let filter: Filter
    let revision: Int
    var count = 64
  }
  @State private var pageFilter = Filter()
  @State private var requestedCount = 64
  @State private var loaded: PageRequest?
  @State private var failedPage: PageRequest?
  @State private var readGeneration = 0
  @State private var ahead = JournalPreviewWindow()
  @State private var ready = false
  @State private var error: String?
  @State private var detail: String?
  @State private var showMap = false
  private var request: PageRequest {
    let filter = Filter(query: query, sort: sort, stars: stars)
    return PageRequest(
      filter: filter, revision: store.revision, count: pageFilter == filter ? requestedCount : 64)
  }
  private var more: Bool { visited.count < (visited.first?.matchCount ?? 0) }

  init(initialPage: [JournalPlace]? = nil, onReview: (() -> Void)? = nil) {
    self.onReview = onReview
    _visited = State(initialValue: initialPage ?? [])
    _ready = State(initialValue: initialPage != nil)
  }

  var body: some View {
    List {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("Restaurant Visits").font(.largeTitle.bold()).layoutPriority(1)
            .accessibilityAddTraits(.isHeader)
          Spacer(minLength: 4)
          Button {
            showMap = true
          } label: {
            Image(systemName: "map").frame(width: 44, height: 44).background(
              .quaternary, in: .rect(cornerRadius: 13))
          }.buttonStyle(.plain).fixedSize().frame(width: 44).accessibilityLabel(
            "Open restaurant map")
        }
        HStack(spacing: 7) {
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search restaurants…", text: $query).textInputAutocapitalization(.never)
              .autocorrectionDisabled().submitLabel(.search).focused($focused).onSubmit {
                focused = false
              }
            if !query.isEmpty {
              Button {
                query = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
              }.foregroundStyle(.secondary).accessibilityLabel("Clear restaurant search")
            }
          }.padding(.horizontal, 12).frame(minHeight: 44).background(
            Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 13))
          Button {
            focused = false
            filters.toggle()
          } label: {
            Image(systemName: filters ? "chevron.up" : "chevron.down").foregroundStyle(
              sort != "Recent" || stars != "All" ? Color.accentColor : Color.secondary
            )
            .frame(width: 44, height: 44).background(
              Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 13))
          }.accessibilityLabel("Restaurant filters")
        }
        if filters {
          VStack(alignment: .leading) {
            Picker("Sort by", selection: $sort) {
              ForEach(["Recent", "Recently Confirmed", "A–Z", "Most Visits"], id: \.self) {
                Text($0)
              }
            }
            Picker("Michelin stars", selection: $stars) {
              ForEach(
                ["All", "1 star", "2 stars", "3 stars", "Lost Stars", "Gained Stars"], id: \.self
              ) { Text($0) }
            }
            if stars != "All" || sort != "Recent" {
              Button("Reset filters") {
                stars = "All"
                sort = "Recent"
              }
            }
          }.pickerStyle(.menu)
        }
      }
      .padding(.top, 10).buttonStyle(.borderless).listRowInsets(
        .init(top: 8, leading: 16, bottom: 4, trailing: 16)
      )
      .listRowSeparator(.hidden).listRowBackground(Color.clear)

      if !visited.isEmpty {
        heading("My restaurants (\(visited.first?.matchCount ?? visited.count))")
        ForEach(JournalIndexedRows(values: visited)) { item in
          card(item.value) { size in
            ahead = JournalPreviewWindow(
              rows: visited, after: item.index, count: item.value.preview.count, size: size,
              preview: \.preview)
          }
          .onAppear { requestNextPage(near: item.index) }
        }
        if more {
          if failedPage == request {
            Button("Retry loading restaurants") {
              Task { await load(request, refresh: loaded == request) }
            }.frame(maxWidth: .infinity)
          } else {
            ProgressView().frame(maxWidth: .infinity)
              .onAppear { requestNextPage(near: visited.count) }
          }
        }
      }
      if !guide.isEmpty {
        heading("Michelin Guide (\(guide.count))")
        ForEach(guide) { place in card(place) }
      }
      if ready && guide.isEmpty && visited.isEmpty {
        if query.isEmpty && stars == "All" {
          ContentUnavailableView(
            "No restaurants yet", systemImage: "fork.knife",
            description: Text("Confirm a visit or search the Michelin Guide to log a restaurant.")
          )
          .listRowSeparator(.hidden)
          if let onReview {
            Button("Review visits", action: onReview)
          } else {
            NavigationLink("Review visits") { JournalReviewView() }
          }
        } else {
          ContentUnavailableView.search(text: query.isEmpty ? stars : query)
        }
      } else if !ready {
        ProgressView().frame(maxWidth: .infinity)
      }
    }
    .listStyle(.plain).scrollContentBackground(.hidden).background(
      Color(uiColor: .systemGroupedBackground)
    )
    .scrollDismissesKeyboard(.immediately)
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(isPresented: $showMap) { JournalMapView() }
    .navigationDestination(item: $detail) { id in JournalRestaurantView(id: id) }
    .modifier(
      PhotoPreheatWindow(assetIDs: ahead.ids, thumbnailSize: ahead.size, scope: "journal.home")
    )
    .onChange(of: focused) { _, focused in if focused { filters = false } }
    .task(id: request) {
      let key = request
      if session.consumeInitialPage(), ready, key.filter == Filter(), key.revision == 0 {
        loaded = PageRequest(filter: key.filter, revision: 0)
      }
      await load(key)
    }.refreshable { await load(request, refresh: true) }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func heading(_ title: String) -> some View {
    Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      .accessibilityAddTraits(.isHeader)
      .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(
        .init(top: 10, leading: 20, bottom: 2, trailing: 16))
  }
  private func card(_ place: JournalPlace, visible: ((CGSize) -> Void)? = nil) -> some View {
    Button {
      detail = place.id
    } label: {
      JournalHomeCard(place: place, visible: visible)
    }.buttonStyle(.plain).accessibilityAddTraits(.isLink)
      .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(
        .init(top: 5, leading: 16, bottom: 8, trailing: 16))
  }
  private func requestNextPage(near index: Int) {
    guard more, index >= visited.count - 8, request.count <= visited.count,
      loaded?.filter == request.filter
    else { return }
    pageFilter = request.filter
    requestedCount = visited.count + 64
  }

  private func load(_ key: PageRequest, refresh: Bool = false) async {
    guard !Task.isCancelled, key == request, refresh || loaded != key else { return }
    failedPage = nil
    if pageFilter != key.filter {
      pageFilter = key.filter
      requestedCount = key.count
    }
    // The screen owns the request, so recycling the footer cannot cancel an in-flight page.
    // On a journal revision, replace the requested window in one snapshot to retain scroll position.
    let append =
      !refresh && loaded?.filter == key.filter && loaded?.revision == key.revision
      && key.count > visited.count
    let offset = append ? visited.count : 0
    let search = key.filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let (order, award) = (key.filter.sort, key.filter.stars)
    readGeneration += 1
    let generation = readGeneration
    do {
      let state = store.signposter.beginInterval(
        "Restaurant page", id: store.signposter.makeSignpostID())
      defer { store.signposter.endInterval("Restaurant page", state) }
      let (page, matches) = try await store.database.read { db in
        try Task.checkCancellation()
        let rows = try JournalRead.home(
          db, query: search, sort: order, stars: award, offset: offset, limit: key.count - offset)
        try Task.checkCancellation()
        let matches =
          !append && award == "All" ? try JournalRead.search(db, search, unvisited: true) : []
        return (rows, matches)
      }
      try Task.checkCancellation()
      guard key == request, generation == readGeneration else { return }
      if append {
        visited += page
      } else {
        visited = page
        guide = matches
      }
      loaded = key
      ready = true
    } catch {
      guard !Task.isCancelled, key == request, generation == readGeneration else { return }
      failedPage = key
      self.error = error.localizedDescription
    }
  }
}
