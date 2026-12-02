import BatchAssetInfoCore
import SwiftUI

/// Drives the image layer directly so a PhotoKit callback doesn't rebuild the enclosing SwiftUI row.
struct PhotoThumbnail: UIViewRepresentable {
  let assetID: String
  var contentMode: ContentMode = .fill
  var resolutionScale: CGFloat = 1
  @Environment(\.displayScale) private var scale

  func makeUIView(context: Context) -> ThumbnailImageView { ThumbnailImageView() }

  func updateUIView(_ view: ThumbnailImageView, context: Context) {
    view.configure(id: assetID, scale: scale * resolutionScale, fill: contentMode == .fill)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: ThumbnailImageView, context: Context)
    -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: 10, height: 10))
  }

  static func dismantleUIView(_ view: ThumbnailImageView, coordinator: Void) { view.stop() }

  static func key(_ id: String, size: CGSize, scale: CGFloat, fill: Bool)
    -> PhotoAssetThumbnailRequestKey?
  {
    guard size.width > 0, size.height > 0 else { return nil }
    let pixelScale = min(
      scale,
      sqrt(
        Double(PhotoAssetThumbnailTarget.maximumPixelCount - 16384) / (size.width * size.height)),
      Double(PhotoAssetThumbnailTarget.maximumDimension) / max(size.width, size.height))
    guard
      let target = try? PhotoAssetThumbnailTarget(
        pointWidth: size.width, pointHeight: size.height, scale: pixelScale)
    else { return nil }
    return try? PhotoAssetThumbnailRequestKey(
      assetIdentifier: id, target: target, contentMode: fill ? .aspectFill : .aspectFit)
  }
}

// Visible requests and preheating use the same pixel-size key.
final class ThumbnailImageView: UIImageView {
  private static let placeholderImage = UIImage(systemName: "photo")
  private static let failureImage = UIImage(systemName: "photo.badge.exclamationmark")
  private var id = ""
  private var scale: CGFloat = 1
  private var fill = true
  private var key: PhotoAssetThumbnailRequestKey?
  private var request: PhotoAssetThumbnailRequestToken?
  private var hasImage = false

  init() {
    super.init(frame: .zero)
    clipsToBounds = true
    tintColor = .secondaryLabel
    backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.055)
    isAccessibilityElement = false
    placeholder()
    NotificationCenter.default.addObserver(
      self, selector: #selector(invalidate),
      name: PhotoAssetThumbnailStore.cacheInvalidatedNotification,
      object: nil)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func configure(id: String, scale: CGFloat, fill: Bool) {
    guard self.id != id || self.scale != scale || self.fill != fill else { return }
    if self.id != id { stop() }
    self.id = id
    self.scale = scale
    self.fill = fill
    if hasImage { contentMode = fill ? .scaleAspectFill : .scaleAspectFit }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    load()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { stop() } else { setNeedsLayout() }
  }

  func stop() {
    request?.cancel()
    request = nil
    key = nil
    if image !== Self.placeholderImage { placeholder() }
  }

  @objc private func invalidate() {
    key = nil
    load()
  }

  private func placeholder(failed: Bool = false) {
    hasImage = false
    contentMode = .center
    image = failed ? Self.failureImage : Self.placeholderImage
  }

  private func load() {
    guard window != nil, !id.isEmpty,
      let next = PhotoThumbnail.key(id, size: bounds.size, scale: scale, fill: fill),
      key != next
    else { return }
    request?.cancel()
    key = next
    request = PhotoAssetThumbnailStore.shared.requestThumbnailOnMainActor(for: next) {
      [weak self] event in
      guard let self, key == next else { return }
      switch event {
      case .image(let result, _):
        hasImage = true
        contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        image = result
      case .failure:
        if !hasImage { placeholder(failed: true) }
      }
    }
  }
}
