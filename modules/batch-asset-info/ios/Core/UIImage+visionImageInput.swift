#if canImport(UIKit)
import ImageIO
import UIKit

extension UIImage {
  func visionImageInput() -> VisionImageInput? {
    guard let cgImage else {
      return nil
    }

    let orientation: CGImagePropertyOrientation = switch imageOrientation {
    case .up: .up
    case .upMirrored: .upMirrored
    case .down: .down
    case .downMirrored: .downMirrored
    case .left: .left
    case .leftMirrored: .leftMirrored
    case .right: .right
    case .rightMirrored: .rightMirrored
    @unknown default: .up
    }

    return VisionImageInput(image: cgImage, orientation: orientation)
  }
}
#endif
