import Foundation

public enum PreviewCardsBenchmarkStrategy: String, CaseIterable, Encodable, Equatable, Sendable {
  case expoPhotoLibraryAssetLoaderPhotoKit = "expo-photo-library-asset-loader-photokit"
  case photoAssetThumbnailStore = "photo-asset-thumbnail-store"
}
