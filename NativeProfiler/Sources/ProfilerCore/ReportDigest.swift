import CryptoKit
import Foundation

/// Length-prefixed UTF-8 fields and big-endian integers preserve the original report format.
package struct ReportDigest {
  private var hasher = SHA256()
  private var buffer = Data()

  package init() {}

  package mutating func add(_ value: some FixedWidthInteger) {
    withUnsafeBytes(of: value.bigEndian) { buffer.append(contentsOf: $0) }
  }

  package mutating func add(_ value: String?) {
    add(UInt8(value == nil ? 0 : 1))
    if let value { add(value) }
  }

  package mutating func add(_ value: String) {
    add(UInt64(value.utf8.count))
    buffer.append(contentsOf: value.utf8)
    if buffer.count >= 65_536 {
      hasher.update(data: buffer)
      buffer.removeAll(keepingCapacity: true)
    }
  }

  package mutating func finish() -> String {
    hasher.update(data: buffer)
    return Self.hex(hasher.finalize())
  }

  package static func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }
}
