import Foundation

extension PalateDatabase {
  func export(format: String, status: String, includePhotos: Bool = true) async throws -> URL {
    guard ["json", "csv"].contains(format),
      ["confirmed", "pending", "rejected", "all"].contains(status)
    else {
      throw StorageError("Unknown export format or visit filter.")
    }
    _ = try open()
    guard let databaseURL else { throw StorageError("Journal unavailable.") }
    let directory = databaseURL.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("exports")
    // A separate, pinned WAL snapshot leaves the journal actor available for interactive queries.
    let task = Task.detached(priority: .utility) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let timestamp = DateFormatter()
      timestamp.locale = Locale(identifier: "en_US_POSIX")
      timestamp.calendar = Calendar(identifier: .gregorian)
      timestamp.timeZone = .gmt
      timestamp.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
      let basename = "palate-export-" + timestamp.string(from: Date())
      let final = directory.appendingPathComponent(basename + "." + format)
      let part = directory.appendingPathComponent(".palate-export-" + UUID().uuidString + ".part")
      guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
        throw StorageError("Could not create export file.")
      }
      defer { try? FileManager.default.removeItem(at: part) }
      let file = try FileHandle(forWritingTo: part)
      do {
        let snapshot = try SQLiteConnection(url: databaseURL, readOnly: true)
        let writer = ExportWriter(file: file, status: status)
        try snapshot.transaction(deferred: true) {
          try writer.write(snapshot, format: format, includePhotos: includePhotos)
        }
        try file.close()
        do {
          try FileManager.default.moveItem(at: part, to: final)
          return final
        } catch CocoaError.fileWriteFileExists {
          let unique = directory.appendingPathComponent(
            basename + "-" + UUID().uuidString + "." + format)
          try FileManager.default.moveItem(at: part, to: unique)
          return unique
        }
      } catch {
        try? file.close()
        throw error
      }
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
