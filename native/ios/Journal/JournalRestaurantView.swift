import MapKit
import SwiftUI

struct JournalRestaurantView: View {
  @Environment(PalateStore.self) private var store
  let id: String
  @State private var place: JournalPlace?
  @State private var guide = JournalGuideDetails()
  @State private var visits: [JournalVisit] = []
  @State private var more = false
  @State private var ready = false
  @State private var edit = false
  @State private var add = false
  @State private var error: String?

  @State private var count = 0
  @State private var videos = [String: Double]()

  private struct Source: Equatable {
    let id: String
    let revision: Int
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
          ForEach(visits) { visit in
            NavigationLink {
              JournalVisitView(id: visit.id)
            } label: {
              VStack(spacing: 0) {
                JournalPhotoStrip(
                  ids: visit.preview, height: 96, cornerRadius: 0, spacing: 0, maximumPhotos: 4,
                  minimumThumbnailWidth: 110, videos: videos)
                HStack {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(
                      visit.start.formatted(
                        .dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                    ).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                    Text(
                      "at \(visit.start.formatted(.dateTime.hour().minute().locale(Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier))))"
                    )
                  }
                  Spacer()
                  Label("\(visit.photoCount.formatted()) photos", systemImage: "photo")
                  Image(systemName: "chevron.right")
                }.font(.footnote).foregroundStyle(PalateStyle.muted).padding(16)
              }.palateCard()
            }
          }
          if more { ProgressView().task(id: visits.last?.id) { await load(append: true) } }
        } else if ready {
          ContentUnavailableView("Restaurant unavailable", systemImage: "fork.knife")
        } else {
          ProgressView().frame(maxWidth: .infinity)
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
      .task(id: Source(id: id, revision: store.revision)) { await load(append: false) }
      .task(id: id) {
        PalateReporting.screen("restaurant")
        PalateReporting.event("restaurant_viewed")
      }
      .modifier(JournalErrorModifier(message: $error))
  }

  private func load(append: Bool) async {
    let (id, after) = (id, append ? visits.last : nil)
    do {
      let (p, g, page, number, media) = try await store.database.read { db in
        let p = append ? nil : try JournalRead.place(db, id: id)
        let g = append ? JournalGuideDetails() : try JournalGuideDetails.load(db, id: id)
        let page = try JournalRead.visits(db, filter: "Confirmed", after: after, restaurantID: id)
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
      if append {
        if visits.last?.id == after?.id {
          visits += page
          videos.merge(media) { _, new in new }
        }
      } else {
        count = number
        videos = media
        place = p
        guide = g
        visits = page
      }
      more = page.count == 64
      ready = true
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
