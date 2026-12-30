import ProfilerCore

public struct StableIdentifierDigest: Equatable, Sendable {
  public private(set) var count = 0
  private var exclusiveOr: UInt64 = 0
  private var sum: UInt64 = 0

  public init() {}

  public mutating func add(_ identifier: String) {
    let identifierHash = FNV1a.hash(identifier.utf8)
    count += 1
    exclusiveOr ^= identifierHash
    sum &+= identifierHash
  }

  public var signature: String {
    "\(count):\(FNV1a.hex(exclusiveOr)):\(FNV1a.hex(sum))"
  }
}
