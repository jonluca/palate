import EventKit
import SwiftUI
import os

struct PalateRootView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var photos
  @Environment(JournalSession.self) private var session
  @AppStorage("hasCompletedOnboarding") private var onboarded = false
  @AppStorage("hasCompletedInitialScan") private var scanned = false
  @AppStorage("fastAnimations") private var fastAnimations = false
  @State private var navigation = PalateNavigation()
  private struct Link: Hashable {
    let path: String
    var photo: Int?
  }
  @State private var path = [Link]()
  private struct Activity: Equatable {
    let active: Bool
    let ready, scanned: Bool
  }
  var body: some View {
    @Bindable var selection = navigation
    ZStack {
      if !session.ready {
        if let problem = session.error {
          ContentUnavailableView {
            Label("Couldn’t open your journal", systemImage: "externaldrive.badge.exclamationmark")
          } description: {
            Text(problem)
          } actions: {
            Button("Try Again") {
              Task { await session.prepare() }
            }
          }
        } else {
          ProgressView("Opening your journal…")
        }
      } else if !scanned {
        if !onboarded {
          OnboardingView { onboarded = true }
        } else {
          PhotoScanView(initial: true) {
            navigation.tab = .review
            scanned = true
          }
        }
      } else {
        TabView(selection: $selection.tab) {
          NavigationStack(path: $path) {
            JournalHomeView(
              initialPage: session.initialPage, onReview: { navigation.tab = .review }
            ).modifier(JournalTabRootVisibility()).navigationDestination(
              for: Link.self
            ) { link in
              let route = link.path
              Group {
                if route.hasPrefix("visit/") {
                  JournalVisitView(
                    id: String(route.dropFirst("visit/".count)), initialPhotoIndex: link.photo)
                } else if route.hasPrefix("restaurant/") {
                  JournalRestaurantView(id: String(route.dropFirst("restaurant/".count)))
                } else {
                  destination(route)
                }
              }.id(link)
            }
          }.tabItem { Label("Restaurants", systemImage: "fork.knife") }.tag(
            PalateNavigation.Tab.restaurants)
          NavigationStack { JournalReviewView().modifier(JournalTabRootVisibility()) }.tabItem {
            Label {
              Text("Review")
            } icon: {
              Image(
                systemName: navigation.tab == .review ? "checkmark.circle.fill" : "checkmark.circle"
              ).environment(\.symbolVariants, .none)
            }
          }.tag(PalateNavigation.Tab.review)
          NavigationStack { JournalStatsView().modifier(JournalTabRootVisibility()) }.tabItem {
            Label {
              Text("Stats")
            } icon: {
              Image(systemName: navigation.tab == .stats ? "chart.bar.fill" : "chart.bar")
                .environment(\.symbolVariants, .none)
            }
          }.tag(PalateNavigation.Tab.stats)
          NavigationStack { PalateSettingsView().modifier(JournalTabRootVisibility()) }.tabItem {
            Label {
              Text("Settings")
            } icon: {
              Image(systemName: navigation.tab == .settings ? "gearshape.fill" : "gearshape")
                .environment(\.symbolVariants, .none)
            }
          }.tag(PalateNavigation.Tab.settings)
        }.modifier(PalateTabBehavior()).tint(PalateStyle.blue).onChange(
          of: navigation.tab
        ) { _, selected in PalateReporting.screen(selected.rawValue) }
        .onAppear { PalateReporting.screen(navigation.tab.rawValue) }

      }
    }
    .modifier(JournalReviewFeedbackOverlay())
    .environment(navigation)
    .transaction {
      if fastAnimations {
        $0.disablesAnimations = true
        $0.animation = nil
      }
    }
    .task(
      id: Activity(
        active: session.presented && session.active, ready: session.ready, scanned: scanned)
    ) {
      guard session.ready, session.presented, session.active else {
        photos.suspendAutomaticRefresh()
        return
      }
      if scanned {
        photos.refreshIfAuthorized(store: store)
        do { try await PalateCalendar.shared.reconcileExportsIfNeeded(store: store) } catch {
          Logger(subsystem: "com.jonluca.palate", category: "Calendar").info(
            "Calendar export recovery deferred.")
        }
      }
      guard !Task.isCancelled else { return }
      do { try await GuideUpdates.shared.refresh(store) } catch {
        Logger(subsystem: "com.jonluca.palate", category: "Guide").info(
          "Offline guide retained; update deferred.")
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
      Task { await PalateCalendar.shared.invalidate() }
    }
    .onChange(of: session.ready && scanned ? session.request : nil, initial: true) { _, request in
      if let request {
        open(request.url)
        session.request = nil
      }
    }
  }

  private func open(_ url: URL) {
    guard let scheme = url.scheme,
      ["palate", "com.jonluca.photo-restaurant-matcher"].contains(scheme)
    else { return }
    let route = ([url.host].compactMap { $0 } + url.pathComponents.filter { $0 != "/" }).joined(
      separator: "/")
    if let target = PalateNavigation.Tab(rawValue: route) {
      navigation.tab = target
      return
    }
    if route.isEmpty {
      navigation.tab = .restaurants
      path = []
      return
    }
    let known = [
      "visits", "restaurants-map", "calendar-import", "rescan", "scan", "settings-imports",
      "settings-advanced", "quick-actions", "resy-import", "tock-import", "opentable-import",
    ]
    guard known.contains(route) || route.hasPrefix("visit/") || route.hasPrefix("restaurant/")
    else { return }
    let photo = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first {
      $0.name == "photo"
    }?.value.flatMap(Int.init)
    navigation.tab = .restaurants
    path = [Link(path: route, photo: photo)]
  }

  @ViewBuilder private func destination(_ route: String) -> some View {
    switch route {
    case "visits": JournalVisitsView()
    case "restaurants-map": JournalMapView()
    case "calendar-import": CalendarImportView()
    case "rescan", "scan": PhotoScanView()
    case "settings-advanced": AdvancedSettingsView()
    case "quick-actions": JournalQuickActionsView()
    case "resy-import": ProviderReviewView(provider: .resy)
    case "tock-import": ProviderReviewView(provider: .tock)
    case "opentable-import": ProviderReviewView(provider: .openTable)
    default: ProviderImportsView()
    }
  }
}

private struct PalateTabBehavior: ViewModifier {
  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 26, *) { content.tabBarMinimizeBehavior(.onScrollDown) } else { content }
  }
}
