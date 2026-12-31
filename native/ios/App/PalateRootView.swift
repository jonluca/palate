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

  private enum Refresh { case suspended, guide, all }
  private var refresh: Refresh {
    guard session.phase == .ready, session.presented, session.active else { return .suspended }
    return scanned ? .all : .guide
  }

  var body: some View {
    let activity = refresh
    ZStack {
      switch session.phase {
      case .idle, .opening: ProgressView()
      case .failed(let problem):
        ContentUnavailableView {
          Label("Couldn’t open your journal", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
          Text(problem)
        } actions: {
          Button("Try Again") { Task { await session.prepare() } }
        }
      case .ready where scanned: tabs
      case .ready where onboarded: PhotoScanView { scanned = true }
      case .ready: OnboardingView { onboarded = true }
      }
    }
    .modifier(JournalReviewFeedbackOverlay())
    .environment(navigation)
    .transaction {
      // Review controls its own timings so a drag can settle even in fast mode.
      if fastAnimations && navigation.tab != .review {
        $0.disablesAnimations = true
        $0.animation = nil
      }
    }
    .task(id: activity) {
      guard activity != .suspended else {
        photos.suspendAutomaticRefresh()
        return
      }
      if activity == .all {
        photos.refreshIfAuthorized(store: store)
        do { try await PalateCalendar.shared.reconcileExportsIfNeeded(store: store) } catch {
          Logger(subsystem: "com.jonluca.palate", category: "Calendar").info("Calendar export recovery deferred.")
        }
      }
      guard !Task.isCancelled else { return }
      do { try await GuideUpdates.shared.refresh(store) } catch {
        Logger(subsystem: "com.jonluca.palate", category: "Guide").info("Offline guide retained; update deferred.")
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
      Task { await PalateCalendar.shared.invalidate() }
    }
    .onChange(of: session.phase == .ready && scanned ? session.request : nil, initial: true) { _, url in
      guard let url else { return }
      navigation.open(url)
      session.request = nil
    }
  }

  private var tabs: some View {
    @Bindable var selection = navigation
    return TabView(selection: $selection.tab) {
      NavigationStack(path: $selection.path) {
        JournalHomeView(initialPage: session.initialPage, onReview: { navigation.tab = .review })
          .modifier(JournalTabRootVisibility())
          .navigationDestination(for: PalateNavigation.Route.self) { route in
            destination(route).id(route)
          }
      }.tabItem { Label("Restaurants", systemImage: "fork.knife") }.tag(PalateNavigation.Tab.restaurants)
      tab(.review, "checkmark.circle") { JournalReviewView() }
      tab(.stats, "chart.bar") { JournalStatsView() }
      tab(.settings, "gearshape") { PalateSettingsView() }
    }.tint(PalateStyle.blue).onChange(of: navigation.tab, initial: true) { _, selected in
      PalateReporting.event(.screen(selected.rawValue))
    }
  }

  private func tab(_ tab: PalateNavigation.Tab, _ icon: String, @ViewBuilder content: () -> some View) -> some View {
    NavigationStack { content().modifier(JournalTabRootVisibility()) }.tabItem {
      Label(tab.rawValue.capitalized, systemImage: navigation.tab == tab ? icon + ".fill" : icon)
        .environment(\.symbolVariants, .none)
    }.tag(tab)
  }

  @ViewBuilder private func destination(_ route: PalateNavigation.Route) -> some View {
    switch route {
    case .visit(let id, let photo): JournalVisitView(id: id, initialPhotoIndex: photo)
    case .restaurant(let id): JournalRestaurantView(id: id)
    case .visits: JournalVisitsView()
    case .map: JournalMapView()
    case .calendar: CalendarImportView()
    case .scan: PhotoScanView()
    case .advanced: AdvancedSettingsView()
    case .quickActions: JournalQuickActionsView()
    case .provider(let provider): ProviderReviewView(provider: provider)
    case .imports: ProviderImportsView()
    }
  }
}
