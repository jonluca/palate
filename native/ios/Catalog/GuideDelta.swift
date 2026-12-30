import CryptoKit
import Foundation

enum GuideDelta {
  enum Failure: Error { case invalidRelease }

  struct Step: Decodable {
    let fromVersion, toVersion, format, sha256, url: String
    let byteLength, targetByteLength: Int
  }

  static func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  static func verified(_ file: URL, size: Int, hash: String) throws {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    // URL resource values can retain a previous size after a file is replaced.
    var count = 0
    var digest = SHA256()
    while let block = try handle.read(upToCount: 262144), !block.isEmpty {
      try Task.checkCancellation()
      count += block.count
      guard count <= size else { throw Failure.invalidRelease }
      digest.update(data: block)
    }
    guard count == size, hex(digest.finalize()) == hash else { throw Failure.invalidRelease }
  }

  static func apply(_ step: Step, source: URL, patch: URL, destination: URL) throws {
    try verified(patch, size: step.byteLength, hash: step.sha256)
    let input = try Data(contentsOf: source, options: .alwaysMapped)
    let delta = try Data(contentsOf: patch, options: .alwaysMapped)
    var position = 0
    func take(_ count: Int) throws -> Range<Int> {
      guard count <= delta.count - position else { throw Failure.invalidRelease }
      defer { position += count }
      return position..<(position + count)
    }
    func number() throws -> Int {
      let offset = try take(4).lowerBound
      return delta.withUnsafeBytes {
        Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
      }
    }
    guard try String(decoding: delta[take(8)], as: UTF8.self) == "MGCATD01",
      try hex(delta[take(32)]) == step.fromVersion,
      try hex(delta[take(32)]) == step.toVersion,
      try number() == step.targetByteLength
    else { throw Failure.invalidRelease }
    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let out = try FileHandle(forWritingTo: destination)
    var finished = false
    defer {
      if !finished {
        try? out.close()
        try? FileManager.default.removeItem(at: destination)
      }
    }
    var written = 0
    while position < delta.count {
      try Task.checkCancellation()
      let code = delta[try take(1).lowerBound]
      guard code == 1 || code == 2 else { throw Failure.invalidRelease }
      let offset = code == 1 ? try number() : 0
      let count = try number()
      guard count > 0, count <= step.targetByteLength - written else {
        throw Failure.invalidRelease
      }
      let range: Range<Int>
      let data: Data
      if code == 1 {
        guard offset <= input.count, count <= input.count - offset else {
          throw Failure.invalidRelease
        }
        data = input
        range = offset..<(offset + count)
      } else {
        data = delta
        range = try take(count)
      }
      for start in stride(from: range.lowerBound, to: range.upperBound, by: 262144) {
        try Task.checkCancellation()
        try out.write(contentsOf: data[start..<min(start + 262144, range.upperBound)])
      }
      written += count
    }
    guard written == step.targetByteLength else { throw Failure.invalidRelease }
    try out.close()
    try verified(destination, size: written, hash: step.toVersion)
    finished = true
  }
}
