import BatchAssetInfoCore

actor KnownLibrary: PhotoLibraryReading {
  let count: Int
  let failAt: Int?
  private(set) var ranges: [Range<Int>] = []
  private(set) var progress: [Int] = []

  init(count: Int, failAt: Int? = nil) {
    self.count = count
    self.failAt = failAt
  }

  func open(path: String, token: String?) -> PhotoLibraryReader.Snapshot {
    .init(count: count, token: "next")
  }

  func page(offset: Int, limit: Int) throws -> [PhotoAssetScanRecord] {
    if offset == failAt { throw PhotoScanError.libraryUnresponsive }
    ranges.append(offset..<(offset + limit))
    return []
  }

  func record(_ done: Int, _ total: Int) {
    precondition(total == count)
    progress.append(done)
  }
}
