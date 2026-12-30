import BatchAssetInfoCore
import Foundation

final class VisionProfileOutcomeAccumulator: @unchecked Sendable {
  private let lock = NSLock()
  private var outcomes: [PhotoAssetClassificationOutcome?]

  init(count: Int) {
    outcomes = Array(repeating: nil, count: count)
  }

  func record(_ outcome: PhotoAssetClassificationOutcome, at index: Int) {
    lock.withLock { outcomes[index] = outcome }
  }

  func snapshot() -> [PhotoAssetClassificationOutcome] {
    lock.withLock { outcomes }.compactMap { $0 }
  }
}
