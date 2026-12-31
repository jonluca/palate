import Foundation
import Photos

/// Retains one PhotoKit snapshot. The journal saves the token only after all pages commit.
public final class PhotoAssetScanSession {
  public static let maximumPageSize = 5_000
  public let changeToken: String?
  private let assets: PHFetchResult<PHAsset>?
  public var totalCount: Int { assets?.count ?? 0 }

  public init(serializedToken: String?) throws {
    try Task.checkCancellation()
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else {
      throw PhotoAssetScanError.photoLibraryAccessRequired(status: status.rawValue)
    }

    let options = PHFetchOptions()
    options.predicate = NSPredicate(
      format: "mediaType IN %@ AND hidden == NO",
      [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue])
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    options.includeAssetSourceTypes = .typeUserLibrary
    options.includeAllBurstAssets = false

    let checkpoint: String?
    let library = PHPhotoLibrary.shared()
    // Expired or oversized history and limited access all require full reconciliation.
    if status == .authorized, let serializedToken,
      let delta = try? Self.changes(in: library, since: serializedToken)
    {
      checkpoint = delta.token
      assets = delta.ids.isEmpty ? nil : PHAsset.fetchAssets(withLocalIdentifiers: delta.ids, options: options)
    } else {
      try Task.checkCancellation()
      // Capture before the full snapshot so concurrent additions remain replayable.
      checkpoint = status == .authorized ? try? Self.serialize(library.currentChangeToken) : nil
      try Task.checkCancellation()
      assets = PHAsset.fetchAssets(with: options)
    }
    changeToken = PHPhotoLibrary.authorizationStatus(for: .readWrite) == status ? checkpoint : nil
  }

  private static func changes(in library: PHPhotoLibrary, since serialized: String) throws
    -> (ids: [String], token: String)?
  {
    guard let checkpoint = PhotoLibraryChangeCheckpoint.decode(
      serialized, authorizationStatus: PHAuthorizationStatus.authorized.rawValue),
      var token = try NSKeyedUnarchiver.unarchivedObject(
        ofClass: PHPersistentChangeToken.self, from: checkpoint.archive)
    else { return nil }

    var changes = PhotoLibraryAssetChanges()
    for (index, change) in try library.fetchPersistentChanges(since: token).enumerated() {
      try Task.checkCancellation()
      guard index < 256 else { return nil }
      let details = try change.changeDetails(for: .asset)
      changes.apply(
        inserted: details.insertedLocalIdentifiers, updated: details.updatedLocalIdentifiers,
        deleted: details.deletedLocalIdentifiers)
      guard changes.candidateIdentifiers.count <= maximumPageSize else { return nil }
      token = change.changeToken
    }
    try Task.checkCancellation()
    return (Array(changes.candidateIdentifiers), try serialize(token))
  }

  private static func serialize(_ token: PHPersistentChangeToken) throws -> String {
    let archive = try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    return try PhotoLibraryChangeCheckpoint(
      archive: archive, authorizationStatus: PHAuthorizationStatus.authorized.rawValue).serialized()
  }

  /// Offsets count examined assets, including those already in the journal.
  public func page(
    offset: Int, limit: Int, knownIdentifiers: ([String]) throws -> Set<String>
  ) throws -> [PhotoAssetScanRecord] {
    try Task.checkCancellation()
    guard (0...totalCount).contains(offset) else {
      throw PhotoAssetScanError.invalidOffset(offset: offset, totalCount: totalCount)
    }
    guard (1...Self.maximumPageSize).contains(limit) else {
      throw PhotoAssetScanError.invalidLimit(limit: limit, maximum: Self.maximumPageSize)
    }
    guard let assets, offset < totalCount else { return [] }
    return try autoreleasepool {
      let end = offset + min(limit, totalCount - offset)
      let batch = assets.objects(at: IndexSet(integersIn: offset..<end))
      try Task.checkCancellation()
      let identifiers = batch.map(\.localIdentifier)
      let known = try knownIdentifiers(identifiers)
      return try zip(batch, identifiers).compactMap { asset, id in
        try Task.checkCancellation()
        return known.contains(id) ? nil : try PhotoAssetScanRecord(asset: asset, id: id)
      }
    }
  }
}
