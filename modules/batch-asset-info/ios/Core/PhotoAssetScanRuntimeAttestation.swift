import Foundation

enum PhotoAssetScanRuntimeAttestation {
  static let schemaVersion = 2
  static let validationRunIDEnvironmentKey = "PALATE_PHOTO_SCAN_VALIDATION_RUN_ID"
  static let validationAttestationPathEnvironmentKey =
    "PALATE_PHOTO_SCAN_VALIDATION_ATTESTATION_PATH"

  struct Metrics: Equatable, Sendable {
    let libraryTotalCount: Int
    let unknownVisibleCount: Int
    let excludedVisibleCount: Int
    let excludedPhotosWithLocation: Int
    let excludedSkippedAssets: Int
  }

  struct Payload: Encodable, Equatable, Sendable {
    let schemaVersion: Int
    let runId: String
    @ExplicitNullString var configuredPhotoScanStrategy: String?
    let resolvedPhotoScanStrategy: String
    let selectedScanKind: String
    let selectedScanImplementation: String
    let libraryTotalCount: Int
    let unknownVisibleCount: Int
    let excludedVisibleCount: Int
    let excludedPhotosWithLocation: Int
    let excludedSkippedAssets: Int
    let observedAtEpochSeconds: Double
  }

  enum ValidationError: Error, Equatable {
    case invalidMetrics
  }

  static func makePayload(
    runID: String,
    selectedScanImplementation: PhotoAssetScanImplementation,
    metrics: Metrics,
    environment: [String: String],
    observedAtEpochSeconds: Double
  ) throws -> Payload {
    guard
      metrics.libraryTotalCount >= 0,
      metrics.unknownVisibleCount >= 0,
      metrics.excludedVisibleCount >= 0,
      metrics.excludedPhotosWithLocation >= 0,
      metrics.excludedSkippedAssets >= 0,
      metrics.unknownVisibleCount == metrics.libraryTotalCount - metrics.excludedVisibleCount,
      metrics.excludedPhotosWithLocation <= metrics.excludedVisibleCount - metrics.excludedSkippedAssets,
      selectedScanImplementation != .legacy || metrics.excludedVisibleCount == 0
    else {
      throw ValidationError.invalidMetrics
    }

    return Payload(
      schemaVersion: schemaVersion,
      runId: runID,
      configuredPhotoScanStrategy: environment[PhotoAssetScanStrategy.environmentKey],
      resolvedPhotoScanStrategy: PhotoAssetScanStrategy.resolve(environment: environment).rawValue,
      selectedScanKind: selectedScanImplementation.scanKind.rawValue,
      selectedScanImplementation: selectedScanImplementation.rawValue,
      libraryTotalCount: metrics.libraryTotalCount,
      unknownVisibleCount: metrics.unknownVisibleCount,
      excludedVisibleCount: metrics.excludedVisibleCount,
      excludedPhotosWithLocation: metrics.excludedPhotosWithLocation,
      excludedSkippedAssets: metrics.excludedSkippedAssets,
      observedAtEpochSeconds: observedAtEpochSeconds
    )
  }

  @discardableResult
  static func writeIfRequested(
    selectedScanImplementation: PhotoAssetScanImplementation,
    metrics: Metrics,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    observedAtEpochSeconds: () -> Double = { Date().timeIntervalSince1970 }
  ) throws -> Bool {
    guard
      let runID = environment[validationRunIDEnvironmentKey], !runID.isEmpty,
      let path = environment[validationAttestationPathEnvironmentKey], !path.isEmpty
    else {
      return false
    }

    let payload = try makePayload(
      runID: runID,
      selectedScanImplementation: selectedScanImplementation,
      metrics: metrics,
      environment: environment,
      observedAtEpochSeconds: observedAtEpochSeconds()
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(payload)
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    return true
  }
}
