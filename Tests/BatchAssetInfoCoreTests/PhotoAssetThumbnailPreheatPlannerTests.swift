import Testing
@testable import BatchAssetInfoCore

@Suite("Photo thumbnail preheat budget")
struct PhotoAssetThumbnailPreheatPlannerTests {
  @Test("The first occurrence wins, even if its rendering is too large")
  func orderedDeduplication() throws {
    let a = try key("a", width: 10)
    let b = try key("b", width: 10)
    let alternate = try key("a", width: 1)
    let budget = PhotoAssetThumbnailPreheatBudget(maximumPixelCount: 10, maximumEstimatedByteCount: .max)
    #expect(budget.select([a, alternate, b]).isEmpty)
    #expect(PhotoAssetThumbnailPreheatBudget.unbounded.select([a, b, alternate, a, b]) == [a, b])
  }

  @Test("Either pixel or byte limit can skip an oversized entry without discarding later matches",
    arguments: [(150, 10000), (10000, 600)])
  func boundedSelection(pixels: Int, bytes: Int) throws {
    let a = try key("first", width: 10)
    let large = try key("too-large", width: 40)
    let b = try key("fits", width: 5)
    let c = try key("extra", width: 1)
    let budget = PhotoAssetThumbnailPreheatBudget(
      maximumPixelCount: UInt64(pixels), maximumEstimatedByteCount: UInt64(bytes))
    #expect(budget.select([a, large, a, b, c]) == [a, b])
  }

  @Test("Zero, negative, and count limits apply after deduplication")
  func keyCountBudget() throws {
    let a = try key("a", width: 1)
    let b = try key("b", width: 1)
    let c = try key("c", width: 1)
    var budget = PhotoAssetThumbnailPreheatBudget.unbounded
    budget.maximumKeyCount = 2
    #expect(budget.select([a, a, b, c]) == [a, b])
    for count in [-1, 0] {
      budget.maximumKeyCount = count
      #expect(budget.select([a, b]).isEmpty)
    }
    let empty = PhotoAssetThumbnailPreheatBudget(maximumPixelCount: 0, maximumEstimatedByteCount: 0)
    #expect(empty.select([a, b]).isEmpty)
  }

  private func key(_ id: String, width: Int) throws -> PhotoAssetThumbnailRequestKey {
    try .init(assetIdentifier: id, target: .init(pixelWidth: width, pixelHeight: 10))
  }
}
