import FirebaseAnalytics
import FirebaseCore
import Foundation
import Sentry

@MainActor enum PalateReporting {
  static let startCrashReporting: Void = {
    #if !DEBUG && !targetEnvironment(simulator)
      if let dsn = Bundle.main.object(forInfoDictionaryKey: "PalateErrorReportingDSN") as? String,
        URL(string: dsn)?.scheme == "https"
      {
        SentrySDK.start { options in
          options.dsn = dsn
          options.environment = "production"
          options.sendDefaultPii = false
          options.enableSwizzling = false
          options.enableAutoSessionTracking = false
          options.enableAutoBreadcrumbTracking = false
          options.maxBreadcrumbs = 0
          options.enableCaptureFailedRequests = false
          options.enableNetworkTracking = false
          options.enableNetworkBreadcrumbs = false
          options.enableDataSwizzling = false
          options.reportAccessibilityIdentifier = false
          options.sendClientReports = false
          options.enableAutoPerformanceTracing = false
          options.enableAppHangTracking = false
          options.enableWatchdogTerminationTracking = false
          options.attachScreenshot = false
          options.attachViewHierarchy = false
          options.enableUIViewControllerTracing = false
          options.enableUserInteractionTracing = false
          options.enableLogs = false
          options.enableMetrics = false
          options.tracesSampleRate = 0
        }
      }
    #endif
  }()

  enum Event {
    case screen(String), visitViewed, restaurantViewed, visitConfirmed, visitRejected, scanStarted
    case scanCompleted(photos: Int, visits: Int), calendarImported(Int), wrappedViewed(year: Int)
    case exportStarted(ExportWriter.Format)
  }

  #if !DEBUG && !targetEnvironment(simulator)
    // The first screen can report its appearance before UIKit commits its first journal frame.
    private static var pendingEvents: [Event]? = []
  #endif

  static func startAnalytics() {
    #if !DEBUG && !targetEnvironment(simulator)
      guard let events = pendingEvents else { return }
      FirebaseApp.configure()
      pendingEvents = nil
      events.forEach(event)
    #endif
  }

  static func event(_ event: Event) {
    #if !DEBUG && !targetEnvironment(simulator)
      if pendingEvents != nil {
        pendingEvents?.append(event)
        return
      }
      switch event {
      case .screen(let name):
        Analytics.logEvent("screen_view", parameters: ["screen_name": name, "screen_class": name])
      case .visitViewed: Analytics.logEvent("visit_viewed", parameters: [:])
      case .restaurantViewed: Analytics.logEvent("restaurant_viewed", parameters: [:])
      case .visitConfirmed: Analytics.logEvent("visit_confirmed", parameters: [:])
      case .visitRejected: Analytics.logEvent("visit_rejected", parameters: [:])
      case .scanStarted: Analytics.logEvent("scan_started", parameters: [:])
      case .scanCompleted(let photos, let visits):
        Analytics.logEvent("scan_completed", parameters: ["photo_count": photos, "visit_count": visits])
      case .exportStarted(let format): Analytics.logEvent("export_started", parameters: ["format": format.rawValue])
      case .calendarImported(let count): Analytics.logEvent("calendar_imported", parameters: ["event_count": count])
      case .wrappedViewed(let year): Analytics.logEvent("wrapped_viewed", parameters: ["year": year])
      }
    #endif
  }

  static func failure(_ operation: StaticString) {
    #if !DEBUG && !targetEnvironment(simulator)
      SentrySDK.capture(message: String(describing: operation))
    #endif
  }
}
