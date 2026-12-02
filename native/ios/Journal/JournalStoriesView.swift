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
    if stats.guideVisits > 0 {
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
    let stories = slides
    VStack(spacing: 12) {
      HStack {
        Text("Stats Stories").font(.headline)
        Spacer()
        Button("Done") { dismiss() }.buttonStyle(.bordered).controlSize(.small)
      }.padding(.horizontal)
      TabView(selection: $index) {
        ForEach(stories.indices, id: \.self) { i in
          VStack {
            HStack {
              Text(stories[i].title).font(.title3.weight(.semibold))
              Spacer()
              Button {
                share(stories[i])
              } label: {
                Label("Share", systemImage: "square.and.arrow.up")
              }.buttonStyle(.bordered).controlSize(.small)
            }.padding(.horizontal)
            ScrollView {
              JournalStoryPoster(story: stories[i], stats: stats, year: year).padding(.horizontal)
                .padding(.bottom)
            }
          }.tag(i)
        }
      }.tabViewStyle(.page(indexDisplayMode: .never))
      HStack(spacing: 8) {
        ForEach(stories.indices, id: \.self) { i in
          Button {
            withAnimation { index = i }
          } label: {
            Capsule().fill(i == index ? .blue : .secondary.opacity(0.35)).frame(
              width: i == index ? 18 : 6, height: 6
            ).padding(.vertical, 8)
          }.accessibilityLabel(stories[i].title)
        }
      }
    }.padding(.vertical, 8).modifier(JournalErrorModifier(message: $error)).sheet(
      isPresented: $sharing
    ) {
      if let sharedImage { JournalShareView(image: sharedImage) }
    }
  }

  private func share(_ story: Story) {
    let poster = JournalStoryPoster(story: story, stats: stats, year: year).frame(width: 390)
      .fixedSize(horizontal: false, vertical: true).environment(\.colorScheme, scheme)
    let renderer = ImageRenderer(content: poster)
    renderer.scale = 3
    sharedImage = renderer.uiImage
    sharing = sharedImage != nil
    if !sharing { error = "Could not generate this story image. Please try again." }
  }
}
