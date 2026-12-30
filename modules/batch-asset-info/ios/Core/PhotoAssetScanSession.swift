import Foundation
import Photos

public final class PhotoAssetScanSession {
  public static let maximumPageSize = 5_000

  private enum ExclusionSource {
    case none
    case identifiers([String])
    case database(PhotoAssetDatabaseIndex)

    init(databasePath: String, identifiers: [String]? = nil) throws {
      let index = try PhotoAssetDatabaseIndex(databasePath: databasePath, identifiers: identifiers)
      // Without exclusions, page directly from the retained PhotoKit result.
      self = index.metricsByIdentifier.isEmpty ? .none : .database(index)
    }
  }

  private let fetchResult: PHFetchResult<PHAsset>?
  private let assetIndexes: [Int]?

  public let libraryTotalCount: Int
  public let excludedVisibleCount: Int
  public let excludedPhotosWithLocation: Int
  public let excludedSkippedAssets: Int

  public var totalCount: Int {
    assetIndexes?.count ?? libraryTotalCount
  }

  public convenience init() throws {
    try self.init(exclusionSource: .none)
  }

  convenience init(assetIdentifiers: [String]) throws {
    try self.init(exclusionSource: .none, assetIdentifiers: assetIdentifiers)
  }

  public convenience init(existingAssetIdentifiers: [String]) throws {
    try self.init(
      exclusionSource: existingAssetIdentifiers.isEmpty ? .none : .identifiers(existingAssetIdentifiers)
    )
  }

  public convenience init(databasePath: String) throws {
    try self.init(exclusionSource: ExclusionSource(databasePath: databasePath))
  }

  public convenience init(databasePath: String, assetIdentifiers: [String]) throws {
    try self.init(
      exclusionSource: ExclusionSource(databasePath: databasePath, identifiers: assetIdentifiers),
      assetIdentifiers: assetIdentifiers)
  }

  private init(exclusionSource: ExclusionSource, assetIdentifiers: [String]? = nil) throws {
    let authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard authorizationStatus == .authorized || authorizationStatus == .limited else {
      throw PhotoAssetScanError.photoLibraryAccessRequired(status: authorizationStatus.rawValue)
    }

    if assetIdentifiers?.isEmpty == true {
      fetchResult = nil
      assetIndexes = nil
      libraryTotalCount = 0
      excludedVisibleCount = 0
      excludedPhotosWithLocation = 0
      excludedSkippedAssets = 0
      return
    }

    let options = PHFetchOptions()
    options.predicate = NSPredicate(
      format: "mediaType IN %@",
      [
        NSNumber(value: PHAssetMediaType.image.rawValue),
        NSNumber(value: PHAssetMediaType.video.rawValue),
      ]
    )
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    options.includeAssetSourceTypes = .typeUserLibrary
    options.includeAllBurstAssets = false
    options.includeHiddenAssets = false

    if assetIdentifiers != nil, let mediaPredicate = options.predicate {
      // Identifier fetches include hidden assets by default; enforce the full-library visibility rule explicitly.
      options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
        mediaPredicate, NSPredicate(format: "hidden == NO"),
      ])
    }

    let fetchedAssets = assetIdentifiers.map { PHAsset.fetchAssets(withLocalIdentifiers: $0, options: options) }
      ?? PHAsset.fetchAssets(with: options)
    fetchResult = fetchedAssets
    libraryTotalCount = fetchedAssets.count

    let plan: PhotoAssetIncrementalScanPlan?
    switch exclusionSource {
    case .none:
      plan = nil
    case .identifiers(let existingAssetIdentifiers):
      plan = PhotoAssetIncrementalScanPlan(
        assetCount: fetchedAssets.count,
        existingAssetIdentifiers: existingAssetIdentifiers,
        assetAt: { index in
          let asset = fetchedAssets.object(at: index)
          return (
            identifier: asset.localIdentifier,
            excludedMetrics: {
              let creationTime = asset.creationDate.map { $0.timeIntervalSince1970 * 1_000 }
              return PhotoAssetScanStoredMetrics(
                hasUsableCreationTime: creationTime?.isFinite == true,
                hasValidLocation: PhotoAssetLocation(asset.location) != nil
              )
            }
          )
        }
      )
    case .database(let databaseIndex):
      plan = PhotoAssetIncrementalScanPlan(
        assetCount: fetchedAssets.count,
        storedMetricsByIdentifier: databaseIndex.metricsByIdentifier,
        identifierAt: { index in
          fetchedAssets.object(at: index).localIdentifier
        }
      )
    }
    assetIndexes = plan?.unknownAssetIndexes
    excludedVisibleCount = plan?.excludedVisibleCount ?? 0
    excludedPhotosWithLocation = plan?.excludedPhotosWithLocation ?? 0
    excludedSkippedAssets = plan?.excludedSkippedAssets ?? 0
  }

  /// An optional lookup skips metadata for saved assets. Offsets always count
  /// examined assets, so a page can be empty and still have a following page.
  public func page(
    offset: Int, limit: Int, knownIdentifiers: (([String]) throws -> Set<String>)? = nil
  ) throws -> PhotoAssetScanPage {
    try Task.checkCancellation()
    guard offset >= 0, offset <= totalCount else {
      throw PhotoAssetScanError.invalidOffset(offset: offset, totalCount: totalCount)
    }
    guard limit > 0, limit <= Self.maximumPageSize else {
      throw PhotoAssetScanError.invalidLimit(limit: limit, maximum: Self.maximumPageSize)
    }

    let pageCount = min(limit, totalCount - offset)
    let endOffset = offset + pageCount
    var assets: [PhotoAssetScanRecord] = []
    assets.reserveCapacity(pageCount)

    if pageCount > 0, let fetchResult, let knownIdentifiers {
      try autoreleasepool {
        let indexes = assetIndexes.map { IndexSet($0[offset..<endOffset]) }
          ?? IndexSet(integersIn: offset..<endOffset)
        let batch = fetchResult.objects(at: indexes)
        try Task.checkCancellation()
        let identifiers = batch.map(\.localIdentifier)
        let known = try knownIdentifiers(identifiers)
        for (asset, id) in zip(batch, identifiers) where !known.contains(id) {
          try Task.checkCancellation()
          assets.append(try PhotoAssetScanRecord(asset: asset, identifier: id))
        }
      }
    } else if let fetchResult {
      for index in offset..<endOffset {
        try Task.checkCancellation()
        let record = try autoreleasepool {
          let assetIndex = assetIndexes?[index] ?? index
          return try PhotoAssetScanRecord(asset: fetchResult.object(at: assetIndex))
        }
        assets.append(record)
      }
    }

    return PhotoAssetScanPage(
      assets: assets,
      offset: offset,
      nextOffset: endOffset < totalCount ? endOffset : nil,
      totalCount: totalCount
    )
  }
}
