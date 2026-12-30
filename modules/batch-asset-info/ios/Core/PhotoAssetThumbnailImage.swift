#if canImport(UIKit)
import UIKit

public typealias PhotoAssetThumbnailImage = UIImage
#else
import AppKit

public typealias PhotoAssetThumbnailImage = NSImage
#endif

func photoAssetThumbnailImageCost(_ image: PhotoAssetThumbnailImage) -> Int {
  #if canImport(UIKit)
  if let cgImage = image.cgImage {
    return cgImage.bytesPerRow * cgImage.height
  }
  let scale = image.scale
  #else
  if let pixels = image.representations.lazy.map({
    Double(max(1, $0.pixelsWide)) * Double(max(1, $0.pixelsHigh))
  }).max() {
    return Int(exactly: pixels * 4) ?? .max
  }
  let scale: CGFloat = 1
  #endif
  let width = max(1, (image.size.width * scale).rounded(.up))
  let height = max(1, (image.size.height * scale).rounded(.up))
  return Int(exactly: width * height * 4) ?? .max
}
