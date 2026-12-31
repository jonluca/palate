import BatchAssetInfoCore
import UIKit

// Visible requests and preheating use the same pixel-size key.
final class ThumbnailImageView: UIImageView {
  var onImageSize: ((CGSize) -> Void)?
  private var source = (id: "", scale: CGFloat(1), fill: true, size: CGSize?.none)
  private var mode: ContentMode { source.fill ? .scaleAspectFill : .scaleAspectFit }
  private var lastSize: CGSize?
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

  func configure(id: String, scale: CGFloat, fill: Bool, size: CGSize?) {
    guard source != (id, scale, fill, size) else { return }
    if source.id != id { stop() }
    source = (id, scale, fill, size)
    lastSize = nil
    if hasImage { contentMode = mode }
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
    lastSize = nil
    if image != nil { placeholder() }
  }

  @objc private func invalidate() {
    stop()
    load()
  }

  private func placeholder(unavailable: Bool = false) {
    hasImage = false
    contentMode = .center
    image = unavailable ? UIImage(systemName: "photo") : nil
  }

  private func load() {
    let size = source.size ?? bounds.size
    guard window != nil, !source.id.isEmpty, lastSize != size,
      let next = PhotoThumbnail.key(source.id, size: size, scale: source.scale, fill: source.fill)
    else { return }
    lastSize = size
    guard key != next else { return }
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
        if !degraded {
          request = nil
          retry.reset()
        }
        hasImage = true
        contentMode = mode
        image = result
        onImageSize?(result.size)
      case .failure(let error):
        request = nil
        guard retry.consumeRetry(for: error) else {
          switch error {
          case .cacheCleared: break  // The invalidation notification reloads visible images.
          case .photoLibraryAccessRequired, .assetNotFound: placeholder(unavailable: true)
          default:
            // A failed zoom upgrade should leave the displayed copy in place.
            if !hasImage { placeholder(unavailable: true) }
          }
          return
        }
        retryTask = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
          guard let self, generation == issued, key == next, window != nil else { return }
          start(next)
        }
      }
    }
  }
}
