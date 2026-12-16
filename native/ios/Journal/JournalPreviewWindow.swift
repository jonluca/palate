import BatchAssetInfoCore
import Foundation

/// A list owns one preheat window. Advancing it must not invalidate the SwiftUI list.
@MainActor
final class JournalPreviewWindow {
  private let owner = UUID()
  private var display: (scope: String, scale: CGFloat)?
  private var hasLease = false
  private var anchor: Int?
  private var forward = true
  private var strips: [[String]] = []
  private var stripSize: CGSize = .zero

  func update<T>(rows: [T], at index: Int, size: CGSize, preview: KeyPath<T, [String]>) {
    guard rows.indices.contains(index), size.width > 0, size.height > 0 else { return }
    // Move three rows at a time. Keep overlap until the visible requests have started.
    let nextAnchor = index - index % 3
    if let anchor, anchor != nextAnchor { forward = nextAnchor > anchor }
    anchor = nextAnchor
    let next =
      forward
      ? rows.dropFirst(nextAnchor + 1).prefix(8).map { $0[keyPath: preview] }
      : rows.prefix(nextAnchor + 2).suffix(8).reversed().map { $0[keyPath: preview] }
    guard size != stripSize || next != strips else { return }
    stripSize = size
    strips = next
    refresh()
  }

  func appear(scope: String, scale: CGFloat) {
    display = (scope, scale)
    refresh()
  }

  func disappear() {
    release()
    display = nil
    anchor = nil
    forward = true
    strips.removeAll()
  }

  func refresh() {
    guard let display else { return }
    // Home, Visits and Review all show edge-to-edge strips of up to three photos.
    var keys: [PhotoAssetThumbnailRequestKey] = []
    keys.reserveCapacity(3 * strips.count)
    for ids in strips where !ids.isEmpty {
      let count = min(3, ids.count)
      let size = CGSize(width: stripSize.width / CGFloat(count), height: stripSize.height)
      guard let target = PhotoThumbnail.target(size: size, scale: display.scale) else { continue }
      for id in ids.prefix(count) {
        if let key = try? PhotoAssetThumbnailRequestKey(assetIdentifier: id, target: target) {
          keys.append(key)
        }
      }
    }
    guard !keys.isEmpty else { return release() }
    PhotoAssetThumbnailStore.shared.updatePreheat(
      ownerID: owner, scopeID: display.scope, candidates: keys)
    hasLease = true
  }

  private func release() {
    guard hasLease else { return }
    PhotoAssetThumbnailStore.shared.endPreheat(ownerID: owner)
    hasLease = false
  }
}
