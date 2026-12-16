import BatchAssetInfoCore
import SwiftUI

/// Drives the image layer directly so a PhotoKit callback doesn't rebuild the enclosing SwiftUI row.
struct PhotoThumbnail: UIViewRepresentable {
  let assetID: String
  var contentMode: ContentMode = .fill
  var resolutionScale: CGFloat = 1
  /// Use the strip's logical tile size before UIKit rounds the individual bounds to pixels.
  var requestSize: CGSize?
  var onImageSize: ((CGSize) -> Void)?
  @Environment(\.displayScale) private var scale

  func makeUIView(context: Context) -> ThumbnailImageView { ThumbnailImageView() }

  func updateUIView(_ view: ThumbnailImageView, context: Context) {
    view.onImageSize = onImageSize
    view.configure(
      id: assetID, scale: scale * resolutionScale, fill: contentMode == .fill, size: requestSize)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: ThumbnailImageView, context: Context)
    -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: 10, height: 10))
  }

  static func dismantleUIView(_ view: ThumbnailImageView, coordinator: Void) {
    view.onImageSize = nil
    view.stop()
  }

  static func key(_ id: String, size: CGSize, scale: CGFloat, fill: Bool)
    -> PhotoAssetThumbnailRequestKey?
  {
    guard let target = target(size: size, scale: scale) else { return nil }
    return try? PhotoAssetThumbnailRequestKey(
      assetIdentifier: id, target: target, contentMode: fill ? .aspectFill : .aspectFit)
  }

  static func target(size: CGSize, scale: CGFloat) -> PhotoAssetThumbnailTarget? {
    guard size.width > 0, size.height > 0 else { return nil }
    let pixelScale = min(
      scale,
      sqrt(
        Double(PhotoAssetThumbnailTarget.maximumPixelCount - 16384) / (size.width * size.height)),
      Double(PhotoAssetThumbnailTarget.maximumDimension) / max(size.width, size.height))
    return try? PhotoAssetThumbnailTarget(
      pointWidth: size.width, pointHeight: size.height, scale: pixelScale)
  }
}
