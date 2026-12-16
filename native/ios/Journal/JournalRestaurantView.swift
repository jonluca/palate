import SwiftUI

struct JournalRestaurantView: View {
  @Environment(PalateStore.self) private var store
  let id: String
  @State private var place: JournalPlace?
  @State private var guide = JournalGuideDetails()
  @State private var visits: [JournalVisit] = []
  @State private var pages = JournalPageWindow<String>()
  @State private var edit = false
  @State private var add = false
  @State private var count = 0
  @State private var videos = [String: Double]()

  private var request: JournalPageWindow<String>.Request {
    pages.request(filter: id, revision: store.revision)
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        if let place {
          RestaurantInfoCard(place: place) { edit = true }
          RestaurantGuideCards(guide: guide)
          HStack {
            Text("VISIT HISTORY").fontWeight(.semibold).tracking(0.5)
            Spacer()
            Text("\(count.formatted()) \(count == 1 ? "visit" : "visits")")
            Button {
              add = true
            } label: {
              Image(systemName: "plus").font(.subheadline).foregroundStyle(PalateStyle.blue)
                .frame(width: 28, height: 28).background(PalateStyle.blue.opacity(0.2), in: .circle)
            }.accessibilityLabel("Add Visit")
          }.font(.footnote).foregroundStyle(PalateStyle.muted).padding(.horizontal, 4).padding(
            .top, 6)
          ForEach(JournalIndexedRows(values: visits)) { item in
            historyCard(item.value)
              .onAppear { requestNextPage(near: item.index) }
          }
        }
        if pages.hasFailed(request) {
          Button("Retry loading restaurant and visits") { Task { await load(request) } }
            .buttonStyle(.bordered).frame(maxWidth: .infinity)
        } else if pages.displayed == nil {
          ProgressView().frame(maxWidth: .infinity)
        } else if place == nil {
          ContentUnavailableView("Restaurant unavailable", systemImage: "fork.knife")
        } else if visits.count < count {
          ProgressView().frame(maxWidth: .infinity)
            .task(id: pages.displayed) { requestNextPage(near: visits.count) }
        }
      }.padding(16)
    }.buttonStyle(.plain)
      .navigationTitle(place?.name ?? "Restaurant").navigationBarTitleDisplayMode(.inline)
      .toolbar(.visible, for: .navigationBar).toolbar(.hidden, for: .tabBar)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            edit = true
          } label: {
            Image(systemName: "pencil")
          }.disabled(place == nil).accessibilityLabel("Edit Restaurant")
        }
      }
      .sheet(isPresented: $edit) { if let place { JournalRestaurantEditView(place: place) } }
      .sheet(isPresented: $add) { if let place { JournalAddVisitView(place: place) } }
      .modifier(JournalPageTask(request: { request }) { await load($0) })
      .task(id: id) {
        PalateReporting.screen("restaurant")
        PalateReporting.event("restaurant_viewed")
      }
  }

  private func historyCard(_ visit: JournalVisit) -> some View {
    let date = Date.FormatStyle(timeZone: visit.timeZone ?? .current)
      .weekday(.abbreviated).month(.abbreviated).day().year()
    return NavigationLink {
      JournalVisitView(id: visit.id)
    } label: {
      VStack(spacing: 0) {
        JournalPhotoStrip(
          ids: visit.preview, height: 96, cornerRadius: 0, spacing: 0, maximumPhotos: 4,
          minimumThumbnailWidth: 110, videos: videos)
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(visit.start.formatted(date)).font(.subheadline.weight(.medium)).foregroundStyle(
              .white)
            Text("at \(JournalVisitRow.time(visit.start, in: visit.timeZone))")
          }
          Spacer()
          Label("\(visit.photoCount.formatted()) photos", systemImage: "photo")
          Image(systemName: "chevron.right")
        }.font(.footnote).foregroundStyle(PalateStyle.muted).padding(16)
      }.palateCard()
    }
  }

  private func requestNextPage(near index: Int) {
    guard visits.count < count else { return }
    pages.advance(near: index, loadedCount: visits.count, request: request)
  }

  private func load(_ key: JournalPageWindow<String>.Request) async {
    guard !Task.isCancelled, key == request, let token = pages.begin(key) else { return }
    let append = pages.isAppend(key)
    let after = append ? visits.last : nil
    let limit = key.count - (append ? visits.count : 0)
    let id = key.filter
    do {
      let (p, g, page, number, media) = try await store.database.read { db in
        try Task.checkCancellation()
        let p = append ? nil : try JournalRead.place(db, id: id)
        let g = append ? JournalGuideDetails() : try JournalGuideDetails.load(db, id: id)
        let page = try JournalRead.visits(
          db, filter: "Confirmed", after: after, restaurantID: id, limit: limit)
        let number =
          append
          ? 0
          : try db.rows(
            "SELECT count(*) AS n FROM visits WHERE restaurantId=? AND status='confirmed'",
            [.text(id)]
          ).first?.int("n") ?? 0
        return (p, g, page, number, try JournalReviewManifest.previewVideos(db, visits: page))
      }
      try Task.checkCancellation()
      guard pages.accepts(token), key == request else { return }
      if append {
        visits += page
        videos.merge(media) { _, new in new }
      } else {
        count = number
        videos = media
        place = p
        guide = g
        visits = page
      }
      pages.succeed(key)
    } catch {
      guard !Task.isCancelled, pages.accepts(token), key == request else { return }
      pages.fail(key)
    }
  }
}
