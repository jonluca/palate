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
      let basename = "palate-export-" + UUID().uuidString
      let final = directory.appendingPathComponent(basename + "." + format)
      let part = directory.appendingPathComponent("." + basename + ".part")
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
        try FileManager.default.moveItem(at: part, to: final)
        return final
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
