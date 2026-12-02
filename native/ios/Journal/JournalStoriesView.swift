import SwiftUI

struct JournalStoriesView: View {
  enum Kind { case overview, michelin, places, habits, deepDive }
  struct Story: Identifiable {
    let kind: Kind
    let title: String
    let icon: String
    let color: Color
    var id: String { title }
  }
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  let stats: JournalStats
  let year: Int
  @State private var index = 0
  @State private var sharedImage: UIImage?
  @State private var sharing = false
  @State private var error: String?
  private var slides: [Story] {
    var result = [
      Story(
        kind: .overview, title: year == 0 ? "All-Time Overview" : "\(year) Overview",
        icon: "fork.knife", color: .orange)
    ]
    if !stats.awards.isEmpty {
      result.append(
        .init(kind: .michelin, title: "Michelin Moments", icon: "star.fill", color: .yellow))
    }
    if !stats.cuisines.isEmpty || !stats.cities.isEmpty {
      result.append(
        .init(kind: .places, title: "Where You Dine", icon: "globe.americas.fill", color: .mint))
    }
    if stats.photos > 0 || !stats.meals.isEmpty {
      result.append(
        .init(kind: .habits, title: "Habits & Captures", icon: "camera.fill", color: .cyan))
    }
    result.append(.init(kind: .deepDive, title: "Deep Dive", icon: "sparkles", color: .purple))
    return result
  }
  var body: some View {
    NavigationStack {
      let stories = slides
      TabView(selection: $index) {
        ForEach(stories.indices, id: \.self) { i in
          ScrollView { JournalStoryPoster(story: stories[i], stats: stats, year: year).padding() }
            .tag(i)
        }
      }
      .tabViewStyle(.page).indexViewStyle(.page(backgroundDisplayMode: .always))
      .navigationTitle("Stats stories").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        ToolbarItem(placement: .primaryAction) {
          Button {
            let poster = JournalStoryPoster(story: stories[index], stats: stats, year: year).frame(
              width: 390
            )
            .fixedSize(horizontal: false, vertical: true).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: poster)
            renderer.scale = 3
            sharedImage = renderer.uiImage
            sharing = sharedImage != nil
            if !sharing { error = "This story could not be rendered. Try sharing it again." }
          } label: {
            Label("Share", systemImage: "square.and.arrow.up")
          }
        }
      }
    }.modifier(JournalErrorModifier(message: $error)).sheet(isPresented: $sharing) {
      if let sharedImage { JournalShareView(image: sharedImage) }
    }
  }
}
