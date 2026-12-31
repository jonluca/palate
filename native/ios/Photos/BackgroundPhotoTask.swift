import BackgroundTasks
import Foundation
import os

enum BackgroundPhotoTask {
  private static let identifier = "com.jonluca.photo-restaurant-matcher.photo-refresh"

  @MainActor static func register(scanner: PhotoScanCoordinator, store: PalateStore) {
    let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      let operation = scanner.background.start {
        try await scanner.refreshInBackground(store: store)
      }
      task.expirationHandler = { @Sendable in operation.cancel() }
      Task {
        let success = await operation.value
        task.setTaskCompleted(success: success)
      }
    }
    if !registered {
      Logger(subsystem: "com.jonluca.palate", category: "Photos").error("Background scan registration failed.")
    }
  }

  static func schedule(_ requested: Bool) async throws {
    let scheduler = BGTaskScheduler.shared
    guard requested else {
      scheduler.cancel(taskRequestWithIdentifier: identifier)
      return
    }
    let request = BGProcessingTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
    request.requiresExternalPower = false
    request.requiresNetworkConnectivity = false
    if #available(iOS 27, *) {
      try await scheduler.submitTaskRequest(request)
    } else {
      try scheduler.submit(request)
    }
  }
}
