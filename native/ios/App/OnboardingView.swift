import EventKit
import Photos
import SwiftUI

struct OnboardingView: View {
  let finish: () -> Void
  @State private var page = 0
  @State private var requestingPage: Int?
  private var requesting: Bool { requestingPage == page }
  private struct Slide {
    let icon: String, color: Color, title: String, subtitle: String, body: String
  }
  private let slides: [Slide] = [
    .init(
      icon: "camera.viewfinder", color: .orange, title: "Welcome to\nPalate",
      subtitle: "Your dining journal, automated",
      body:
        "We scan your photos and calendar events to find restaurant visits and create a beautiful log of your culinary adventures."
    ),
    .init(
      icon: "photo.stack", color: .green, title: "Access Your\nPhotos",
      subtitle: "Privacy-first scanning",
      body:
        "We need access to your photo library to find restaurant visits. Your photos never leave your device—all analysis happens locally."
    ),
    .init(
      icon: "calendar", color: .blue, title: "Connect Your\nCalendar",
      subtitle: "Optional but recommended",
      body:
        "Calendar access helps us match your photos with restaurant reservations for more accurate visit detection."
    ),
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
        "See your favorite spots, Michelin experiences, cuisine preferences, and get a yearly wrapped of your foodie adventures."
    ),
  ]
  var body: some View {
    GeometryReader { outer in
      ZStack(alignment: .bottom) {
        LinearGradient(
          colors: [
            Color(red: 6 / 255, green: 8 / 255, blue: 13 / 255),
            Color(red: 10 / 255, green: 14 / 255, blue: 21 / 255),
            Color(red: 16 / 255, green: 23 / 255, blue: 35 / 255),
          ], startPoint: .topLeading, endPoint: .bottomTrailing
        ).ignoresSafeArea()
        TabView(selection: $page) {
          ForEach(slides.indices, id: \.self) { index in
            let slide = slides[index]
            let custom = index == 3
            ScrollView {
              VStack(spacing: 8) {
                Image(systemName: slide.icon).resizable().scaledToFit()
                  .frame(width: custom ? 36 : 48, height: custom ? 36 : 48)
                  .foregroundStyle(slide.color).frame(
                    width: custom ? 96 : 128, height: custom ? 96 : 128
                  )
                  .background(slide.color.opacity(0.2), in: .circle).padding(.bottom, 16)
                Text(slide.title).font(custom ? .title.bold() : .largeTitle.bold())
                  .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text(slide.subtitle).font(.subheadline.weight(.medium)).foregroundStyle(
                  .white.opacity(0.8)
                )
                .padding(.horizontal, 16).padding(.vertical, 8).background(
                  .white.opacity(0.1), in: .capsule)
                if custom {
                  OnboardingCalendars(active: page == index).padding(.top, 16)
                } else {
                  Text(slide.body).font(.body).lineSpacing(3).foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320).padding(.top, 4)
                }
              }.frame(maxWidth: .infinity).padding(.horizontal, 32)
                .frame(
                  minHeight: max(0, outer.size.height - 158), alignment: custom ? .top : .center
                )
                .padding(.top, custom ? 122 : 12)
            }.scrollBounceBehavior(.basedOnSize).tag(index)
          }
        }.tabViewStyle(.page(indexDisplayMode: .never)).padding(.bottom, 148)
        VStack(spacing: 14) {
          HStack {
            Text("STEP \(page + 1) OF \(slides.count)").font(.caption.bold()).tracking(0.8)
              .foregroundStyle(.white.opacity(0.64))
            Spacer()
            HStack(spacing: 8) {
              ForEach(slides.indices, id: \.self) { i in
                Capsule().fill(i == page ? .white : .white.opacity(0.3)).frame(
                  width: i == page ? 24 : 7, height: i == page ? 8 : 7)
              }
            }
            .padding(.horizontal, 10).padding(.vertical, 8).background(
              .white.opacity(0.06), in: .capsule
            ).overlay { Capsule().strokeBorder(.white.opacity(0.08)) }.accessibilityHidden(true)
          }
          Button(action: next) {
            Group {
              if requesting {
                ProgressView().tint(.white)
              } else {
                Text(page == slides.count - 1 ? "Get Started" : "Continue").font(.headline)
              }
            }
            .frame(maxWidth: .infinity, minHeight: 54).background(
              PalateStyle.blue, in: .rect(cornerRadius: 18))
          }.disabled(requesting)
        }.padding(16).background(
          Color(red: 12 / 255, green: 16 / 255, blue: 24 / 255).opacity(0.83),
          in: .rect(cornerRadius: 28)
        )
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.04)) }
        .padding(.horizontal, 16).padding(.bottom, 12)
      }.buttonStyle(.plain)
        #if DEBUG
          .overlay(alignment: .topTrailing) {
            if page < slides.count - 1 {
              Button("Skip", action: finish).padding().background(.ultraThinMaterial, in: .capsule)
              .padding(12)
            }
          }
        #endif
    }
  }
  private func next() {
    guard !requesting else { return }
    Task {
      let original = page
      requestingPage = original
      defer { if requestingPage == original { requestingPage = nil } }
      if original == 1 && PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      }
      if original == 2 {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .notDetermined || status == .writeOnly {
          _ = try? await PalateCalendar.shared.request()
        }
      }
      guard page == original else { return }
      if original == slides.count - 1 { finish() } else { withAnimation { page += 1 } }
    }
  }
}
