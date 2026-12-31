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
    func take(_ count: Int) throws -> Data {
      guard count <= delta.count - position else { throw Failure.invalidRelease }
      defer { position += count }
      return delta[position..<(position + count)]
    }
    func number() throws -> Int {
      try take(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    }
    guard try String(decoding: take(8), as: UTF8.self) == "MGCATD01",
      try hex(take(32)) == step.fromVersion, try hex(take(32)) == step.toVersion,
      try number() == step.targetByteLength
    else { throw Failure.invalidRelease }

    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    do {
      let out = try FileHandle(forWritingTo: destination)
      var written = 0
      while position < delta.count {
        let bytes: Data
        switch try take(1).first {
        case 1: // Copy a range of the previous release.
          let offset = try number(), count = try number()
          guard offset <= input.count, count <= input.count - offset else { throw Failure.invalidRelease }
          bytes = input[offset..<(offset + count)]
        case 2: bytes = try take(number())
        default: throw Failure.invalidRelease
        }
        guard !bytes.isEmpty, bytes.count <= step.targetByteLength - written else {
          throw Failure.invalidRelease
        }
        for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: 262144) {
          try Task.checkCancellation()
          try out.write(contentsOf: bytes[start..<min(start + 262144, bytes.endIndex)])
        }
        written += bytes.count
      }
      try out.close()
      try verified(destination, size: step.targetByteLength, hash: step.toVersion)
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }
}
