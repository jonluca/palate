@preconcurrency import Photos

public enum PhotoLibraryAuthorization {
  public static func requestIfNeeded(timeoutMilliseconds: Int) async -> PHAuthorizationStatus {
    let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard current == .notDetermined else { return current }
    return await waitForStatus(timeoutMilliseconds: timeoutMilliseconds) { receive in
      PHPhotoLibrary.requestAuthorization(for: .readWrite, handler: receive)
    }
  }

  static func waitForStatus(
    timeoutMilliseconds: Int, request: (@escaping @Sendable (PHAuthorizationStatus) -> Void) -> Void
  ) async -> PHAuthorizationStatus {
    guard !Task.isCancelled, timeoutMilliseconds > 0 else { return .notDetermined }
    let (stream, result) = AsyncStream<PHAuthorizationStatus>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let timeout = Task {
      try await Task.sleep(for: .milliseconds(timeoutMilliseconds))
      result.finish()
    }
    defer { timeout.cancel() }
    request { status in
      result.yield(status)
      result.finish()
    }
    var iterator = stream.makeAsyncIterator()
    return await iterator.next() ?? .notDetermined
  }

  public static func name(for status: PHAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: "notDetermined"
    case .restricted: "restricted"
    case .denied: "denied"
    case .authorized: "authorized"
    case .limited: "limited"
    @unknown default: "unknown"
    }
  }

  public static func permitsReading(_ status: PHAuthorizationStatus) -> Bool {
    status == .authorized || status == .limited
  }
}
