import BatchAssetInfoCore

protocol PhotoLibraryReading: Actor {
  func open(path: String, token: String?) throws -> PhotoLibraryReader.Snapshot
  func page(offset: Int, limit: Int) throws -> [PhotoAssetScanRecord]
}
