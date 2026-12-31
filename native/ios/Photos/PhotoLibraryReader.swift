import BatchAssetInfoCore
import Foundation
import Photos

/// Only read-only operations cross this boundary. A slow synchronous PhotoKit
/// request can return after the caller pauses without reaching any journal writes.
actor PhotoLibraryReader: PhotoLibraryReading {
  private let queue = DispatchSerialQueue(
    label: "com.jonluca.palate.photo-library", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  struct Snapshot: Sendable {
    let count: Int
    let token: String?
  }

  private var source: (PhotoAssetScanSession, SQLiteConnection?)?

  static func libraryCount() async throws -> Int {
    try await read {
      let options = PHFetchOptions()
      options.includeAssetSourceTypes = .typeUserLibrary
      options.predicate = NSPredicate(format: "mediaType IN %@", [1, 2])
      return PHAsset.fetchAssets(with: options).count
    }
  }

  func open(path: String, token: String?) throws -> Snapshot {
    try Task.checkCancellation()
    let scan = try PhotoAssetScanSession(serializedToken: token)
    try Task.checkCancellation()
    let count = scan.totalCount
    source = nil
    if count > 0 {
      let journal = try SQLiteConnection(url: URL(fileURLWithPath: path), readOnly: true)
      // A fresh import has no previous assets to exclude. Each page covers a
      // disjoint slice of the same snapshot, and the writer still ignores conflicts.
      source = (scan, try journal.hasRow("SELECT 1 FROM photos LIMIT 1") ? journal : nil)
    }
    return Snapshot(count: count, token: scan.changeToken)
  }

  func page(offset: Int, limit: Int) throws -> [PhotoAssetScanRecord] {
    try Task.checkCancellation()
    guard let (session, journal) = source else { throw PhotoScanError.invalidCheckpoint }
    return try session.page(offset: offset, limit: limit) { ids in
      try Self.knownIdentifiers(ids, in: journal)
    }
  }

  // During reconciliation most identifiers are already saved. Return only
  // misses across the SQLite boundary so known pages decode zero rows.
  static func knownIdentifiers(_ ids: [String], in journal: SQLiteConnection?) throws -> Set<String> {
    guard let journal, !ids.isEmpty else { return [] }
    let values = "(?)" + String(repeating: ",(?)", count: ids.count - 1)
    var saved = Set(ids)
    try journal.forEach(
      """
      WITH batch(id) AS (VALUES \(values))
      SELECT id FROM batch WHERE NOT EXISTS (SELECT 1 FROM photos p WHERE p.id=batch.id)
      """, ids.map(SQLValue.text)
    ) {
      if let id = $0.string("id") { saved.remove(id) }
    }
    return saved
  }

  /// PhotoKit's synchronous reads have no cancellation handle. Bound each
  /// individual read, never the duration of a large but progressing scan.
  static func read<Value: Sendable>(
    timeout: Duration = .seconds(45), _ operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    try Task.checkCancellation()
    let (stream, result) = AsyncThrowingStream<Value, Error>.makeStream()
    let worker = Task {
      do {
        let value = try await operation()
        result.yield(value)
        result.finish()
      } catch { result.finish(throwing: error) }
    }
    let deadline = Task {
      try await Task.sleep(for: timeout)
      result.finish(throwing: PhotoScanError.libraryUnresponsive)
    }
    defer {
      worker.cancel()
      deadline.cancel()
    }
    var iterator = stream.makeAsyncIterator()
    guard let value = try await iterator.next() else { throw CancellationError() }
    try Task.checkCancellation()
    return value
  }
}
