import BatchAssetInfoCore
import Foundation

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

  private var session: PhotoAssetScanSession?
  private var journal: SQLiteConnection?

  func open(path: String, token: String?) throws -> Snapshot {
    try Task.checkCancellation()
    let scan = try PhotoLibraryChangeScan(serializedToken: token)
    try Task.checkCancellation()
    let count = scan.session.totalCount
    journal = count > 0 ? try SQLiteConnection(url: URL(fileURLWithPath: path), readOnly: true) : nil
    session = scan.session
    return Snapshot(count: count, token: scan.changeToken)
  }

  func page(offset: Int, limit: Int) throws -> [PhotoAssetScanRecord] {
    try Task.checkCancellation()
    guard let session, let journal else { throw PhotoScanError.invalidCheckpoint }
    return try session.page(offset: offset, limit: limit) { ids in
      guard !ids.isEmpty else { return [] }
      let placeholders = "?" + String(repeating: ",?", count: ids.count - 1)
      var saved = Set<String>(minimumCapacity: ids.count)
      try journal.forEach("SELECT id FROM photos WHERE id IN (\(placeholders))", ids.map(SQLValue.text)) {
        if let id = $0.string("id") { saved.insert(id) }
      }
      return saved
    }.assets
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
