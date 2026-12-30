import ProfilerCore

struct ThumbnailScrollOrderedIdentifierDigest: Equatable, Sendable {
  private(set) var count = 0
  private var hash = FNV1a.offset

  mutating func add(_ identifier: String) {
    // A separator and ordinal make concatenation boundaries and repeated positions explicit.
    hash = FNV1a.hash(identifier.utf8, startingAt: hash)
    hash = FNV1a.hash([0xff], startingAt: hash)
    hash = withUnsafeBytes(of: UInt64(count).littleEndian) { FNV1a.hash($0, startingAt: hash) }
    count += 1
  }

  var signature: String { "\(count):\(FNV1a.hex(hash))" }
}
