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
  private var id = ""
  private var scale: CGFloat = 1
  private var fill = true
  private var key: PhotoAssetThumbnailRequestKey?
  private var request: PhotoAssetThumbnailRequestToken?
  private var hasImage = false
  private var generation: UInt = 0
  private var retry = PhotoAssetThumbnailRetryPolicy()
  private var retryTask: Task<Void, Never>?

  init() {
    super.init(frame: .zero)
    clipsToBounds = true
    tintColor = .secondaryLabel
    backgroundColor = .clear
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
    generation &+= 1
    retryTask?.cancel()
    retryTask = nil
    retry.reset()
    request?.cancel()
    request = nil
    key = nil
    if image != nil { placeholder() }
  }

  @objc private func invalidate() {
    stop()
    load()
  }

  private func placeholder() {
    hasImage = false
    contentMode = .center
    image = nil
  }

  private func load() {
    guard window != nil, !id.isEmpty,
      let next = PhotoThumbnail.key(id, size: bounds.size, scale: scale, fill: fill),
      key != next
    else { return }
    retry.reset()
    start(next)
  }

  private func start(_ next: PhotoAssetThumbnailRequestKey) {
    generation &+= 1
    let issued = generation
    retryTask?.cancel()
    retryTask = nil
    request?.cancel()
    key = next
    request = PhotoAssetThumbnailStore.shared.requestThumbnailOnMainActor(for: next) {
      [weak self] event in
      guard let self, generation == issued, key == next else { return }
      switch event {
      case .image(let result, let degraded):
        if !degraded { retry.reset() }
        hasImage = true
        contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        image = result
      case .failure(let error):
        placeholder()
        guard retry.consumeRetry(for: error) else { return }
        retryTask = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
          guard let self, generation == issued, key == next, window != nil else { return }
          start(next)
        }
      }
    }
  }
}
