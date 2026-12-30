import BatchAssetInfoCore

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

enum InitialImagePixelSize {
  static func read(_ image: PhotoAssetThumbnailImage) -> (width: Int, height: Int) {
    #if canImport(UIKit)
      if let cgImage = image.cgImage {
        return (cgImage.width, cgImage.height)
      }
      return (
        Int(exactly: (image.size.width * image.scale).rounded(.up)) ?? 0,
        Int(exactly: (image.size.height * image.scale).rounded(.up)) ?? 0
      )
    #elseif canImport(AppKit)
      if let representation = image.representations.max(by: {
        Double($0.pixelsWide) * Double($0.pixelsHigh) < Double($1.pixelsWide) * Double($1.pixelsHigh)
      }) {
        return (representation.pixelsWide, representation.pixelsHigh)
      }
      return (
        Int(exactly: image.size.width.rounded(.up)) ?? 0,
        Int(exactly: image.size.height.rounded(.up)) ?? 0
      )
    #endif
  }
}
