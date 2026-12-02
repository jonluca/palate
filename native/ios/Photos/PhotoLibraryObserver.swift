import Photos

final class PhotoLibraryObserver: NSObject, PHPhotoLibraryChangeObserver {
  private let changed: @Sendable () -> Void

  init(changed: @escaping @Sendable () -> Void) { self.changed = changed }
  func photoLibraryDidChange(_ changeInstance: PHChange) { changed() }
}
