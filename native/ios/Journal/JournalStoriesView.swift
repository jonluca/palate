import SwiftUI

struct JournalStoriesView: View {
  enum Story: String {
    case overview = "Overview", michelin = "Michelin Moments", places = "Where You Dine"
    case habits = "Habits & Captures", deepDive = "Deep Dive"
  }

  private func title(_ story: Story) -> String {
    let period = panels.year.map(String.init) ?? "All-Time"
    return story == .overview ? period + " Overview" : story.rawValue
  }

  private struct SharedImage: Identifiable {
    let image: UIImage
    var id: ObjectIdentifier { ObjectIdentifier(image) }
  }
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @State private var selection = Story.overview
  @State private var sharedImage: SharedImage?
  @State private var error: String?
  let panels: JournalStatsPanels

  private var slides: [Story] {
    let stats = panels.stats
    var result: [Story] = [.overview]
    if stats.guideVisits > 0 { result.append(.michelin) }
    if !stats.cuisines.isEmpty || !stats.cities.isEmpty { result.append(.places) }
    if stats.photos > 0 || !stats.meals.isEmpty { result.append(.habits) }
    return result + [.deepDive]
  }

  var body: some View {
    let stories = slides
    VStack(spacing: 12) {
      HStack {
        Text("Stats Stories").font(.headline)
        Spacer()
        Button("Done") { dismiss() }.buttonStyle(.bordered).controlSize(.small)
      }.padding(.horizontal)
      TabView(selection: $selection) {
        ForEach(stories, id: \.self) { story in
          let poster = JournalStoryPoster(story: story, panels: panels)
          VStack {
            HStack {
              Text(title(story)).font(.title3.weight(.semibold))
              Spacer()
              Button("Share", systemImage: "square.and.arrow.up") { share(poster) }
                .buttonStyle(.bordered).controlSize(.small)
            }.padding(.horizontal)
            ScrollView { poster.padding(.horizontal).padding(.bottom) }
          }.tag(story)
        }
      }.tabViewStyle(.page(indexDisplayMode: .never))
      HStack(spacing: 8) {
        ForEach(stories, id: \.self) { story in
          Button {
            withAnimation { selection = story }
          } label: {
            Capsule().fill(story == selection ? .blue : .secondary.opacity(0.35))
              .frame(width: story == selection ? 18 : 6, height: 6).padding(.vertical, 8)
          }.accessibilityLabel(title(story))
        }
      }
    }.padding(.vertical, 8).modifier(JournalErrorModifier(message: $error))
      .sheet(item: $sharedImage) { JournalShareView(item: $0.image) }
  }

  private func share(_ poster: JournalStoryPoster) {
    let renderer = ImageRenderer(content: poster.frame(width: 390)
      .fixedSize(horizontal: false, vertical: true).environment(\.colorScheme, scheme))
    renderer.scale = 3
    if let image = renderer.uiImage {
      sharedImage = SharedImage(image: image)
    } else {
      error = "Could not generate this story image. Please try again."
    }
  }
}
