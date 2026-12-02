import Photos
import SwiftUI

struct OnboardingView: View {
  let finish: () -> Void
  @State private var page = 0
  @State private var requesting = false
  private struct Slide {
    let icon: String, color: Color, title: String, subtitle: String, body: String
  }
  private let slides: [Slide] = [
    .init(
      icon: "camera.viewfinder", color: .orange, title: "Welcome to\nPalate",
      subtitle: "Your dining journal, automated",
      body:
        "Discover restaurant visits in your photos and calendar, then keep your favorite meals together."
    ),
    .init(
      icon: "photo.stack", color: .green, title: "Access Your\nPhotos",
      subtitle: "Privacy-first scanning",
      body:
        "Palate looks for restaurant visits in your photo library. Photo analysis happens on your device."
    ),
    .init(
      icon: "calendar", color: .blue, title: "Connect Your\nCalendar",
      subtitle: "Optional but recommended",
      body: "Match your photos with restaurant reservations for more accurate visit detection."),
    .init(
      icon: "checklist", color: .cyan, title: "Choose Your\nCalendars",
      subtitle: "Select which to sync", body: ""),
    .init(
      icon: "fork.knife", color: .purple, title: "Review Your\nVisits",
      subtitle: "Confirm and organize",
      body:
        "Review detected visits, confirm the restaurant, and build your personal dining history with photos and memories."
    ),
    .init(
      icon: "chart.bar.fill", color: .yellow, title: "Track Your\nJourney",
      subtitle: "Discover your dining habits",
      body:
        "Explore your favorite spots, Michelin experiences, cuisines, and dining year in review."),
  ]
  var body: some View {
    ZStack {
      LinearGradient(
        colors: [Color(white: 0.025), slides[page].color.opacity(0.10), .black],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ).ignoresSafeArea()
      VStack {
        HStack {
          Spacer()
          Button("Skip", action: finish).padding().foregroundStyle(.secondary)
        }
        TabView(selection: $page) {
          ForEach(slides.indices, id: \.self) { index in
            let slide = slides[index]
            ScrollView {
              VStack(spacing: 14) {
                Image(systemName: slide.icon).font(.system(size: 48, weight: .medium))
                  .foregroundStyle(slide.color).frame(width: 100, height: 100).background(
                    slide.color.opacity(0.13), in: .circle)
                Text(slide.title).font(.system(.largeTitle, design: .rounded, weight: .bold))
                  .multilineTextAlignment(.center)
                Text(slide.subtitle).font(.headline)
                if index == 3 {
                  VStack(alignment: .leading, spacing: 12) { CalendarSelectionView() }.padding()
                } else {
                  Text(slide.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                }
              }.frame(maxWidth: .infinity).padding(.top, 28)
            }.defaultScrollAnchor(.center).tag(index)
          }
        }.tabViewStyle(.page(indexDisplayMode: .always))
        Button {
          Task {
            let original = page
            requesting = true
            defer { requesting = false }
            if original == 1 { _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
            if original == 2 { _ = try? await PalateCalendar.shared.request() }
            if original == slides.count - 1 {
              finish()
            } else if page == original {
              withAnimation { page += 1 }
            }
          }
        } label: {
          Text(page == slides.count - 1 ? "Get Started" : "Continue").font(.headline).frame(
            maxWidth: .infinity
          ).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(requesting).padding(24)
      }
    }
  }
}
