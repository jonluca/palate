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
  private struct Filter: Equatable, Sendable {
    var query = "", sort = "Recent", stars = "All"
  }
  private typealias PageRequest = JournalPageWindow<Filter>.Request
  @State private var pages = JournalPageWindow<Filter>()
  @State private var ahead = JournalPreviewWindow()
  @State private var ready = false
  @State private var guideUnavailable = false
  @State private var detail: String?
  @State private var showMap = false
  private var currentFilter: Filter { Filter(query: query, sort: sort, stars: stars) }
  private var request: PageRequest {
    pages.request(filter: currentFilter, revision: store.revision)
  }
  private var more: Bool { visited.count < (visited.first?.matchCount ?? 0) }

  init(initialPage: [JournalPlace]? = nil, onReview: (() -> Void)? = nil) {
    self.onReview = onReview
    _visited = State(initialValue: initialPage ?? [])
    _ready = State(initialValue: initialPage != nil)
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top) {
          Text("Restaurant Visits").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Spacer()
          Button {
            showMap = true
          } label: {
            controlIcon("map", active: false, tint: PalateStyle.blue)
          }
          .accessibilityLabel("Open restaurant map")
        }
        PhotoRefreshIndicator()
        HStack(spacing: 8) {
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(PalateStyle.muted)
            TextField("Search restaurants...", text: $query).accessibilityLabel(
              "Search restaurants"
            )
            .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
            .submitLabel(.search).onSubmit { focused = false }
            if !query.isEmpty {
              Button {
                query = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
              }
              .foregroundStyle(PalateStyle.muted).accessibilityLabel("Clear restaurant search")
            }
          }.font(.callout).padding(.horizontal, 12).frame(minHeight: 44)
            .background(PalateStyle.surface.opacity(0.7), in: .rect(cornerRadius: 16))
          Button {
            focused = false
            filters.toggle()
          } label: {
            controlIcon(
              filters ? "chevron.up" : "chevron.down", active: filters || activeFilters,
              tint: filters || activeFilters ? PalateStyle.blue : PalateStyle.muted)
          }.accessibilityLabel("Sort and filter restaurants")
        }
        if activeFilters {
          HStack {
            Text(
              [
                stars == "All" ? nil : stars,
                sort == "Recent" ? nil : sort.replacingOccurrences(of: "–", with: "-"),
              ].compactMap { $0 }.joined(separator: " · ")
            ).font(.footnote).foregroundStyle(PalateStyle.secondaryText)
            Spacer()
            Button("Reset") {
              sort = "Recent"
              stars = "All"
            }.font(.subheadline.weight(.medium))
              .foregroundStyle(PalateStyle.blue).frame(minHeight: 44).accessibilityLabel(
                "Reset restaurant sort and filters")
          }
        }
        if filters {
          PalateFilterPills(
            options: ["Recent", "Recently Confirmed", "A–Z", "Most Visits"], selection: $sort
          ) {
            $0 == "A–Z" ? "A-Z" : $0
          }
          PalateFilterPills(
            options: ["All", "1 star", "2 stars", "3 stars", "Lost Stars", "Gained Stars"],
            selection: $stars)
        }
        if pages.hasFailed(request) || guideUnavailable {
          VStack(alignment: .leading, spacing: 8) {
            Text(
              pages.hasFailed(request)
                ? "Couldn't load your saved restaurants." : "Couldn't search the Michelin Guide.")
            Button("Try again") { Task { await load(request, refresh: true) } }.buttonStyle(
              .bordered)
          }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(PalateStyle.surface.opacity(0.7), in: .rect(cornerRadius: 16))
        } else if searching {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Searching the Michelin Guide…").font(.footnote).foregroundStyle(
              PalateStyle.secondaryText)
          }
        }
        if !visited.isEmpty {
          heading("My Restaurants (\(visited.first?.matchCount ?? visited.count))").padding(.top, 4)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 16)
        .padding(.bottom, 12)
        .buttonStyle(.plain)
      ScrollViewReader { scroller in
        List {
          if !visited.isEmpty {
            ForEach(JournalIndexedRows(values: visited)) { item in
              card(item.value) { size in
                ahead.update(rows: visited, at: item.index, size: size, preview: \.preview)
              }
              .onAppear { requestNextPage(near: item.index) }
            }
            if more {
              if pages.hasFailed(request) {
                Button("Retry loading restaurants") {
                  Task { await load(request, refresh: pages.displayed == request) }
                }.frame(maxWidth: .infinity)
              } else {
                ProgressView().frame(maxWidth: .infinity)
                  .task(id: pages.displayed) { requestNextPage(near: visited.count) }
              }
            }
          }
          if !guide.isEmpty {
            heading("Michelin Guide (\(guide.count))").id("guide.header").listRowInsets(
              .init(top: 0, leading: 16, bottom: 8, trailing: 16)
            ).listRowSeparator(.hidden).listRowBackground(Color.clear)
            ForEach(guide) { place in card(place, guideResult: true) }
          }
          if ready && guide.isEmpty && visited.isEmpty && !searching && !guideUnavailable
            && !pages.hasFailed(request)
          {
            VStack(spacing: filteringResults ? 12 : 20) {
              if filteringResults {
                Image(systemName: "magnifyingglass").font(.system(size: 40)).foregroundStyle(
                  PalateStyle.muted)
                Text(emptyResults).foregroundStyle(PalateStyle.secondaryText)
                Button(
                  stars == "All"
                    ? "Clear search"
                    : trimmedQuery.isEmpty ? "Clear filter" : "Clear search and filter"
                ) {
                  query = ""
                  stars = "All"
                }.buttonStyle(.bordered).controlSize(.large)
              } else {
                Image(systemName: "fork.knife").font(.system(size: 36)).foregroundStyle(.orange)
                  .frame(width: 80, height: 80).background(PalateStyle.surface, in: .circle)
                VStack(spacing: 8) {
                  Text("No Restaurants Yet").font(.title2.weight(.semibold))
                  Text(
                    "Scan your camera roll to discover photos from restaurant visits, then confirm them to build your dining history."
                  )
                  .foregroundStyle(PalateStyle.secondaryText).frame(maxWidth: 320)
                }
                if let onReview {
                  Button("Start Review", action: onReview).buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
              }
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 32)
              .listRowSeparator(.hidden).listRowBackground(Color.clear)
          } else if !ready {
            ForEach(0..<5, id: \.self) { _ in
              VStack(alignment: .leading, spacing: 8) {
                HStack {
                  RoundedRectangle(cornerRadius: 4).frame(maxWidth: 200).frame(height: 18)
                  Spacer()
                  RoundedRectangle(cornerRadius: 4).frame(width: 40, height: 16)
                }
                RoundedRectangle(cornerRadius: 4).frame(maxWidth: 120).frame(height: 14)
                HStack {
                  Spacer()
                  RoundedRectangle(cornerRadius: 4).frame(width: 16, height: 16)
                }
              }.foregroundStyle(PalateStyle.surface).padding(16).palateCard()
                .accessibilityHidden(true).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
          }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).environment(
          \.defaultMinListRowHeight, 0
        )
        .refreshable { await load(request, refresh: true) }
        .onChange(of: pages.displayed?.filter) { before, after in
          guard before != nil, before != after else { return }
          if let first = visited.first {
            scroller.scrollTo(first.id, anchor: .top)
          } else if !guide.isEmpty {
            scroller.scrollTo("guide.header", anchor: .top)
          }
        }
      }
    }
    .background(Color.black)
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(isPresented: $showMap) { JournalMapView() }
    .navigationDestination(item: $detail) { id in JournalRestaurantView(id: id) }
    .modifier(PhotoPreheatWindow(window: ahead, scope: "journal.home"))
    .modifier(
      JournalPageTask(request: { request }) { key in
        if session.consumeInitialPage(), ready, key.filter == Filter(), key.revision == 0 {
          pages.succeed(key)
        }
        await load(key)
      }
    )
    .onChange(of: focused) { _, active in if active { filters = false } }
  }

  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var filteringResults: Bool { !trimmedQuery.isEmpty || stars != "All" }
  private var activeFilters: Bool { sort != "Recent" || stars != "All" }
  private var searching: Bool {
    !trimmedQuery.isEmpty && stars == "All" && pages.displayed?.filter != currentFilter
      && !pages.hasFailed(request)
  }
  private var emptyResults: String {
    if stars == "All" { return "No restaurants match \"\(trimmedQuery)\"." }
    return trimmedQuery.isEmpty
      ? "No saved restaurants match this filter."
      : "No saved restaurants match \"\(trimmedQuery)\" with this filter."
  }
  private func controlIcon(_ name: String, active: Bool, tint: Color) -> some View {
    Image(systemName: name).font(.system(size: name == "map" ? 18 : 16))
      .foregroundStyle(tint).frame(width: 44, height: 44)
      .background(
        active ? PalateStyle.blue.opacity(0.15) : PalateStyle.surface.opacity(0.7),
        in: .rect(cornerRadius: 16)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 16).strokeBorder(
          active ? PalateStyle.blue.opacity(0.25) : PalateStyle.border)
      }
  }
  private func heading(_ title: String) -> some View {
    Text(title.uppercased()).font(.footnote.weight(.semibold)).tracking(0.4).foregroundStyle(
      PalateStyle.muted
    )
    .accessibilityAddTraits(.isHeader).padding(.leading, 4)
  }
  private func card(
    _ place: JournalPlace, guideResult: Bool = false, visible: ((CGSize) -> Void)? = nil
  ) -> some View {
    Button {
      detail = place.id
    } label: {
      JournalHomeCard(place: place, guideResult: guideResult, visible: visible)
    }.buttonStyle(.plain).accessibilityAddTraits(.isLink)
      .journalListCard()
  }
  private func requestNextPage(near index: Int) {
    guard more else { return }
    pages.advance(near: index, loadedCount: visited.count, request: request)
  }

  private func load(_ key: PageRequest, refresh: Bool = false) async {
    guard !Task.isCancelled, key == request,
      let generation = pages.begin(key, refresh: refresh)
    else { return }
    let append = !refresh && pages.isAppend(key)
    let offset = append ? visited.count : 0
    let search = key.filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let previousGuide: JournalRead.GuideSearchPage?
    if !refresh, !guideUnavailable, let displayed = pages.displayed,
      displayed.filter.stars == "All"
    {
      previousGuide = .init(
        revision: displayed.revision,
        query: displayed.filter.query.trimmingCharacters(in: .whitespacesAndNewlines),
        unvisited: true, results: guide)
    } else {
      previousGuide = nil
    }
    let (order, award) = (key.filter.sort, key.filter.stars)
    do {
      let state = store.signposter.beginInterval(
        "Restaurant page", id: store.signposter.makeSignpostID())
      defer { store.signposter.endInterval("Restaurant page", state) }
      let (page, matches, unavailable) = try await store.database.read { db in
        try Task.checkCancellation()
        let rows = try JournalRead.home(
          db, query: search, sort: order, stars: award, offset: offset, limit: key.count - offset)
        try Task.checkCancellation()
        if !append && award == "All" && !search.isEmpty {
          do {
            let matches = try JournalRead.search(
              db, search, unvisited: true, revision: key.revision, previous: previousGuide)
            return (rows, matches, false)
          } catch {
            try Task.checkCancellation()
            return (rows, [], true)
          }
        }
        return (rows, [], false)
      }
      try Task.checkCancellation()
      guard key == request, pages.accepts(generation) else { return }
      if append {
        visited += page
      } else {
        visited = page
        guide = matches
        guideUnavailable = unavailable
      }
      pages.succeed(key)
      ready = true
    } catch {
      guard !Task.isCancelled, key == request, pages.accepts(generation) else { return }
      pages.fail(key)
      ready = true
    }
  }
}
