import Foundation

enum PhotoAssetScanStrategy: String, Equatable, Sendable {
  static let environmentKey = "PALATE_PHOTO_SCAN_STRATEGY"

  case legacy
  case incremental

  static func resolve(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> PhotoAssetScanStrategy {
    environment[environmentKey].flatMap(Self.init(rawValue:)) ?? .incremental
  }
}
