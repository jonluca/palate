struct PhotoAssetClassificationPipelineScheduler: Sendable {
  let itemCount: Int
  let maximumInFlight: Int

  var completedCount: Int { nextIndex - activeIndices.count }
  private(set) var activeIndices: Set<Int> = []
  private var nextIndex = 0

  init(itemCount: Int, maximumInFlight: Int) {
    precondition(itemCount >= 0, "Photo classification itemCount must be non-negative")
    precondition(maximumInFlight > 0, "Photo classification maximumInFlight must be positive")
    self.itemCount = itemCount
    self.maximumInFlight = maximumInFlight
  }

  var isComplete: Bool {
    completedCount == itemCount
  }

  mutating func fillAvailableSlots() -> Range<Int> {
    let count = min(maximumInFlight - activeIndices.count, itemCount - nextIndex)
    let indices = nextIndex..<(nextIndex + count)
    nextIndex += count
    activeIndices.formUnion(indices)
    return indices
  }

  @discardableResult
  mutating func complete(index: Int) -> Bool {
    activeIndices.remove(index) != nil
  }

  @discardableResult
  mutating func cancelUnstarted() -> Range<Int> {
    defer { nextIndex = itemCount }
    return nextIndex..<itemCount
  }
}
