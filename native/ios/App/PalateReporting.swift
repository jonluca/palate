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

  #if !DEBUG && !targetEnvironment(simulator)
    // The first screen can report its appearance before UIKit commits its first journal frame.
    private static var pendingEvents: [(String, [String: Any])]? = []
  #endif

  static func startAnalytics() {
    #if !DEBUG && !targetEnvironment(simulator)
      guard let events = pendingEvents else { return }
      FirebaseApp.configure()
      pendingEvents = nil
      for (name, fields) in events { Analytics.logEvent(name, parameters: fields) }
    #endif
  }

  static func event(_ name: String, fields: [String: Any] = [:]) {
    #if !DEBUG && !targetEnvironment(simulator)
      if pendingEvents != nil {
        pendingEvents?.append((name, fields))
      } else {
        Analytics.logEvent(name, parameters: fields)
      }
    #endif
  }

  static func screen(_ name: String) {
    event("screen_view", fields: ["screen_name": name, "screen_class": name])
  }

  static func failure(_ operation: StaticString) {
    #if !DEBUG && !targetEnvironment(simulator)
      SentrySDK.capture(message: String(describing: operation))
    #endif
  }
}
