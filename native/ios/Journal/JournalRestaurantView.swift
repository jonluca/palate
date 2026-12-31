import SwiftUI

struct JournalRestaurantView: View {
  @Environment(PalateStore.self) private var store
  let id: String
  private enum Sheet: Identifiable {
    case edit, add
    var id: Self { self }
  }
  private struct Restaurant: Sendable {
    let place: JournalPlace
    let guide: JournalGuideDetails
    let count: Int

    init?(_ db: SQLiteConnection, id: String) throws {
      guard let place = try JournalRead.place(db, id: id) else { return nil }
      self.place = place
      guide = try JournalGuideDetails.load(db, id: id)
      count = try db.first(
        "SELECT count(*) AS n FROM visits WHERE restaurantId=? AND status='confirmed'", [.text(id)]
      )?.int("n") ?? 0
    }
  }

  @State private var restaurant: Restaurant?
  @State private var sheet: Sheet?
  @State private var visits: [JournalVisit] = []
  @State private var pages = JournalPageWindow<String>()
  @State private var videos = [String: Double]()
  private var more: Bool { visits.count < (restaurant?.count ?? 0) }

  private var request: JournalPageWindow<String>.Request {
    pages.request(filter: id, revision: store.revision)
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        if let restaurant {
          RestaurantInfoCard(place: restaurant.place) { sheet = .edit }
          RestaurantGuideCards(guide: restaurant.guide)
          HStack {
            Text("VISIT HISTORY").fontWeight(.semibold).tracking(0.5)
            Spacer()
            Text(JournalStats.visitCount(restaurant.count))
            Button("Add Visit", systemImage: "plus") { sheet = .add }
              .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).tint(PalateStyle.blue)
          }.font(.footnote).foregroundStyle(PalateStyle.muted).padding(.horizontal, 4).padding(.top, 6)
          ForEach(JournalIndexedRows(values: visits)) { item in
            historyCard(item.value)
              .onAppear { requestNextPage(near: item.index) }
          }
        }
        if pages.hasFailed(request) {
          Button("Retry loading restaurant and visits") { Task { await load(request) } }
            .buttonStyle(.bordered).frame(maxWidth: .infinity)
        } else if pages.displayed == nil || more {
          ProgressView().frame(maxWidth: .infinity)
            .task(id: pages.displayed) { requestNextPage(near: visits.count) }
        } else if restaurant == nil {
          ContentUnavailableView("Restaurant unavailable", systemImage: "fork.knife")
        }
      }.padding(16)
    }.buttonStyle(.plain)
      .navigationTitle(restaurant?.place.name ?? "Restaurant").navigationBarTitleDisplayMode(.inline)
      .toolbar(.visible, for: .navigationBar).toolbar(.hidden, for: .tabBar)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Edit Restaurant", systemImage: "pencil") { sheet = .edit }.disabled(restaurant == nil)
        }
      }
      .sheet(item: $sheet) { action in
        if let place = restaurant?.place {
          switch action {
          case .edit: JournalRestaurantEditView(place: place)
          case .add: JournalAddVisitView(place: place)
          }
        }
      }
      .modifier(JournalPageTask(request: { request }) { await load($0) })
      .task(id: id) {
        PalateReporting.event(.screen("restaurant"))
        PalateReporting.event(.restaurantViewed)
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
            if !visit.allDay { Text("at \(JournalVisitRow.time(visit.start, in: visit.timeZone))") }
          }
          Spacer()
          Label("\(visit.photoCount.formatted()) photos", systemImage: "photo")
          Image(systemName: "chevron.right")
        }.font(.footnote).foregroundStyle(PalateStyle.muted).padding(16)
      }.palateCard()
    }
  }

  private func requestNextPage(near index: Int) {
    guard more else { return }
    pages.advance(near: index, loadedCount: visits.count, request: request)
  }

  private func load(_ key: JournalPageWindow<String>.Request) async {
    await pages.load(key, current: request) { append in
      let after = append ? visits.last : nil
      let limit = key.count - (append ? visits.count : 0)
      return try await store.database.read { db in
        try Task.checkCancellation()
        let info = append ? nil : try Restaurant(db, id: key.filter)
        let page = try JournalRead.visits(db, after: after, restaurantID: key.filter, limit: limit)
        return (info, page, try JournalReviewManifest.previewVideos(db, visits: page))
      }
    } apply: { result, append in
      let (info, page, media) = result
      if append {
        visits += page
        videos.merge(media) { _, new in new }
      } else {
        restaurant = info
        visits = page
        videos = media
      }
    }
  }
}
