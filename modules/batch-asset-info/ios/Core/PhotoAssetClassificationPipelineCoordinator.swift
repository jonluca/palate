import Foundation

final class PhotoAssetClassificationPipelineCoordinator: @unchecked Sendable {
  static let shared = PhotoAssetClassificationPipelineCoordinator()

  private let stateQueue = DispatchQueue(
    label: "com.jonluca.palate.photo-classification-pipeline.global-sessions",
    qos: .userInitiated
  )
  private var scheduler = PhotoAssetClassificationPipelineGlobalScheduler()
  private var sessions: [UUID: PhotoAssetClassificationPipelineSession] = [:]

  private init() {}

  func enqueue(_ session: PhotoAssetClassificationPipelineSession) {
    stateQueue.async { [self] in
      sessions[session.id] = session
      guard scheduler.enqueue(sessionID: session.id) != nil else {
        return
      }
      session.start()
    }
  }

  func removePending(sessionIDs: Set<UUID>) {
    stateQueue.async { [self] in
      // The active session keeps its place until its Vision work actually drains.
      for id in scheduler.cancel(sessionIDs: sessionIDs).pendingSessionIDs {
        sessions.removeValue(forKey: id)
      }
    }
  }

  func sessionDidFinish(id: UUID) {
    stateQueue.async { [self] in
      sessions.removeValue(forKey: id)
      guard let nextSessionID = scheduler.finish(sessionID: id) else {
        return
      }
      sessions[nextSessionID]?.start()
    }
  }
}
