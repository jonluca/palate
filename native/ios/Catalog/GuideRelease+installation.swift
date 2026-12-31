import Compression
import Foundation

extension GuideRelease {
  // Stream to a temporary file so the whole guide never has to fit in memory.
  func unpack(from resources: URL, into directory: URL) throws -> URL {
    let source = resources.appendingPathComponent("michelin-catalog.sqlite.lzma")
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let decoder = try InputFilter(.decompress, using: .lzma) { try input.read(upToCount: $0) }

    let file = directory.appendingPathComponent(UUID().uuidString)
    guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    defer { try? FileManager.default.removeItem(at: file) }
    let output = try FileHandle(forWritingTo: file)
    var remaining = artifact.byteLength
    while let block = try decoder.readData(ofLength: 262144), !block.isEmpty {
      try Task.checkCancellation()
      guard block.count <= remaining else { throw GuideDelta.Failure.invalidRelease }
      try output.write(contentsOf: block)
      remaining -= block.count
    }
    try output.close()
    try GuideDelta.verified(file, size: artifact.byteLength, hash: version)
    return try install(file, in: directory)
  }

  func install(_ verifiedFile: URL, in directory: URL) throws -> URL {
    let destination = directory.appendingPathComponent(datasetVersion + ".sqlite")
    let fm = FileManager.default
    if fm.fileExists(atPath: destination.path) {
      _ = try fm.replaceItemAt(destination, withItemAt: verifiedFile)
    } else {
      try fm.moveItem(at: verifiedFile, to: destination)
    }
    return destination
  }
}
