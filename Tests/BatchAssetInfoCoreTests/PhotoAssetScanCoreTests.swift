import BatchAssetInfoCore
import Testing

@Suite("Photo asset scan core")
struct PhotoAssetScanCoreTests {
  @Test("The maximum page size bounds photo reads")
  func maximumPageSize() {
    #expect(PhotoAssetScanSession.maximumPageSize == 5_000)
  }

  @Test("Scan errors describe invalid bounds without Photos access")
  func invalidBounds() {
    let offsetError = PhotoAssetScanError.invalidOffset(offset: -1, totalCount: 10)
    let limitError = PhotoAssetScanError.invalidLimit(limit: 0, maximum: 5_000)

    #expect(offsetError.localizedDescription.contains("-1"))
    #expect(limitError.localizedDescription.contains("5000"))
  }
}
