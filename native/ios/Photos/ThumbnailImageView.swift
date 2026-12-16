import BatchAssetInfoCore
import UIKit

// Visible requests and preheating use the same pixel-size key.
final class ThumbnailImageView: UIImageView {
  var onImageSize: ((CGSize) -> Void)?
  private var id = ""
  private var scale: CGFloat = 1
  private var fill = true
  private var requestSize: CGSize?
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
    guard self.id != id || self.scale != scale || self.fill != fill || requestSize != size
    else { return }
    if self.id != id { stop() }
    self.id = id
    self.scale = scale
    self.fill = fill
    requestSize = size
    lastSize = nil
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
    let size = requestSize ?? bounds.size
    guard window != nil, !id.isEmpty, lastSize != size,
      let next = PhotoThumbnail.key(id, size: size, scale: scale, fill: fill)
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
        contentMode = fill ? .scaleAspectFill : .scaleAspectFit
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
