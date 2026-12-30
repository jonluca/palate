import Testing
@testable import PhotosProfilerSupport

@Suite("Stable identifier digest")
struct StableIdentifierDigestTests {
  @Test("Digest is independent of fetch result ordering")
  func orderIndependent() {
    var forward = StableIdentifierDigest()
    var reverse = StableIdentifierDigest()

    let identifiers = ["asset-a", "asset-b", "asset-c"]
    var ordered = ThumbnailScrollOrderedIdentifierDigest()
    for id in identifiers {
      forward.add(id)
      ordered.add(id)
    }
    for id in identifiers.reversed() { reverse.add(id) }

    #expect(forward == reverse)
    #expect(forward.signature == "3:7e43245925a5160a:7ac96b0b70ef28ec")
    #expect(ordered.signature == "3:dff2c66000f3aa58")
  }

  @Test("Report privacy checks nested values and keys after JSON unescaping")
  func privacy() throws {
    let assets = [ProfileAsset(identifier: "private/asset+1", mediaType: .image)]
    #expect(try ProfileAsset.identifiersAbsent(from: ["kind": ["summary"]], assets: assets))
    #expect(try !ProfileAsset.identifiersAbsent(from: ["kind": ["error private/asset+1"]], assets: assets))
    #expect(try !ProfileAsset.identifiersAbsent(from: ["private/asset+1": 1], assets: assets))
  }

  @Test("Digest changes when an identifier is missing")
  func missingIdentifier() {
    var complete = StableIdentifierDigest()
    var incomplete = StableIdentifierDigest()

    ["asset-a", "asset-b"].forEach { complete.add($0) }
    incomplete.add("asset-a")

    #expect(complete != incomplete)
    #expect(complete.count == 2)
    #expect(incomplete.count == 1)
  }
}
