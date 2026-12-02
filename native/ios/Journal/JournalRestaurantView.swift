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

  var body: some View {
    List {
      if let p = place {
        Section {
          Text(p.name).font(.title.bold())
          if !p.cuisine.isEmpty { Text(p.cuisine).foregroundStyle(.secondary) }
          if !p.award.isEmpty { Label(p.award, systemImage: "star.fill").foregroundStyle(.orange) }
          if !p.address.isEmpty {
            Button {
              MKMapItem(placemark: .init(coordinate: p.coordinate)).openInMaps()
            } label: {
              Label(p.address, systemImage: "mappin.and.ellipse")
            }
          }
          let phone = p.phone.isEmpty ? guide.phone : p.phone
          if !phone.isEmpty,
            let url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" })
          {
            Link(destination: url) { Label(phone, systemImage: "phone") }
          }
          let website = p.website.isEmpty ? guide.website : p.website
          if let url = URL(string: website),
            ["https", "http"].contains(url.scheme?.lowercased() ?? "")
          {
            Link(destination: url) { Label("Website", systemImage: "globe") }
          }
          if p.price > 0 {
            Text(String(repeating: "$", count: min(5, p.price)))
          } else if !guide.price.isEmpty {
            Text(guide.price)
          }
          if !p.notes.isEmpty { Text(p.notes) }
          Button("Edit restaurant details") { edit = true }
        }
        if guide.currentListing != nil || !guide.description.isEmpty || !guide.facilities.isEmpty
          || !guide.guideURL.isEmpty
        {
          Section("Michelin Guide") {
            if let current = guide.currentListing {
              LabeledContent("Current listing", value: current)
            }
            if !guide.description.isEmpty {
              VStack(alignment: .leading, spacing: 6) {
                Text("Inspector’s notes").font(.caption).foregroundStyle(.secondary)
                Text(guide.description)
              }
            }
            if !guide.facilities.isEmpty {
              Text(guide.facilities.replacingOccurrences(of: ",", with: " · ")).font(.footnote)
            }
            if let url = URL(string: guide.guideURL), url.scheme == "https" {
              Link("Open Michelin Guide", destination: url)
            }
          }
        }
        if !guide.awards.isEmpty {
          Section {
            DisclosureGroup("Award history") { ForEach(guide.awards, id: \.self) { Text($0) } }
          }
        }
        Section("Visit history") {
          Button {
            add = true
          } label: {
            Label("Add visit", systemImage: "plus.circle")
          }
          ForEach(visits) { v in
            NavigationLink {
              JournalVisitView(id: v.id)
            } label: {
              JournalVisitRow(visit: v)
            }
          }
          if more { ProgressView().task(id: visits.last?.id) { await load(append: true) } }
        }
      } else if ready {
        ContentUnavailableView("Restaurant unavailable", systemImage: "fork.knife")
      } else {
        ProgressView()
      }
    }
    .navigationTitle("Restaurant").navigationBarTitleDisplayMode(.inline).toolbar(
      .visible, for: .navigationBar
    )
    .sheet(isPresented: $edit) { if let place { JournalRestaurantEditView(place: place) } }
    .sheet(isPresented: $add) { if let place { JournalAddVisitView(place: place) } }
    .task(id: store.revision) { await load(append: false) }
    .task(id: id) {
      PalateReporting.screen("restaurant")
      PalateReporting.event("restaurant_viewed")
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func load(append: Bool) async {
    let (id, after) = (id, append ? visits.last : nil)
    do {
      let (p, g, page) = try await store.database.read { db in
        let p = append ? nil : try JournalRead.place(db, id: id)
        let g = append ? JournalGuideDetails() : try JournalGuideDetails.load(db, id: id)
        return (
          p, g, try JournalRead.visits(db, filter: "Confirmed", after: after, restaurantID: id)
        )
      }
      try Task.checkCancellation()
      if append {
        if visits.last?.id == after?.id { visits += page }
      } else {
        place = p
        guide = g
        visits = page
      }
      more = page.count == 64
      ready = true
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
