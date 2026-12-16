import Foundation
import Photos

/// Owns preparation only. The caller checkpoints the returned token after durable metadata import.
public final class PhotoLibraryChangeScan {
  public enum Mode: String {
    case full
    case delta
  }

  public let session: PhotoAssetScanSession
  public let changeToken: String?
  public let mode: Mode

  /// Without a database path, return the raw candidates. The journal checks for
  /// known IDs one page at a time instead of preparing a library-wide index.
  public init(databasePath: String? = nil, serializedToken: String?) throws {
    try Task.checkCancellation()
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else {
      throw PhotoAssetScanError.photoLibraryAccessRequired(status: status.rawValue)
    }
    let library = PHPhotoLibrary.shared()

    // Changes to the selected asset set need a full reconciliation. Never advance a limited-scope token.
    if status == .authorized,
      let serializedToken,
      let checkpoint = PhotoLibraryChangeCheckpoint.decode(serializedToken, authorizationStatus: status.rawValue),
      let token = try? NSKeyedUnarchiver.unarchivedObject(
        ofClass: PHPersistentChangeToken.self, from: checkpoint.archive)
    {
      do {
        let history = try library.fetchPersistentChanges(since: token)
        var changes = PhotoLibraryAssetChanges()
        var lastToken = token
        for (index, change) in history.enumerated() {
          try Task.checkCancellation()
          // For a long backlog, walking the snapshot in pages is preferable
          // to building an unbounded identifier set before the first page.
          if index >= 256 { throw HistoryTooLarge() }
          let details = try change.changeDetails(for: .asset)
          changes.apply(
            inserted: details.insertedLocalIdentifiers,
            updated: details.updatedLocalIdentifiers,
            deleted: details.deletedLocalIdentifiers
          )
          if changes.candidateIdentifiers.count > PhotoAssetScanSession.maximumPageSize {
            throw HistoryTooLarge()
          }
          lastToken = change.changeToken
        }
        try Task.checkCancellation()
        // A stable retained result contains all candidates through lastToken. Later events remain replayable.
        let nextToken = try Self.serialize(lastToken, authorizationStatus: status.rawValue)
        let ids = Array(changes.candidateIdentifiers)
        let deltaSession = try databasePath.map {
          try PhotoAssetScanSession(databasePath: $0, assetIdentifiers: ids)
        } ?? PhotoAssetScanSession(assetIdentifiers: ids)
        session = deltaSession
        changeToken = PHPhotoLibrary.authorizationStatus(for: .readWrite) == status ? nextToken : nil
        mode = .delta
        return
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // Expired tokens, unavailable details, and malformed history all retain the established full path.
      }
    }

    // Capture BEFORE both the database read and PhotoKit snapshot, so concurrent additions are replayed.
    try Task.checkCancellation()
    let checkpoint = status == .authorized
      ? try? Self.serialize(library.currentChangeToken, authorizationStatus: status.rawValue)
      : nil
    try Task.checkCancellation()
    session = try databasePath.map { try PhotoAssetScanSession(databasePath: $0) }
      ?? PhotoAssetScanSession()
    changeToken = PHPhotoLibrary.authorizationStatus(for: .readWrite) == status ? checkpoint : nil
    mode = .full
  }

  private struct HistoryTooLarge: Error {}

  private static func serialize(_ token: PHPersistentChangeToken, authorizationStatus: Int) throws -> String {
    let archive = try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    return try PhotoLibraryChangeCheckpoint(archive: archive, authorizationStatus: authorizationStatus).serialized()
  }
}
