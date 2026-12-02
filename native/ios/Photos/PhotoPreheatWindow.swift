import BatchAssetInfoCore
import SwiftUI

/// Leases a bounded PhotoKit preheat window for the next visible rows of a list.
struct PhotoPreheatWindow: ViewModifier {
  @Binding var window: JournalPreviewWindow
  let scope: String
  @State private var owner = UUID()
  @State private var hasLease = false
  @Environment(\.displayScale) private var scale

  func body(content: Content) -> some View {
    let preview = window
    let keys = preview.ids.prefix(PhotoAssetThumbnailPreheatRequest.maximumPayloadSize).compactMap {
      PhotoThumbnail.key($0, size: preview.size, scale: scale, fill: true)
    }
    content
      .onAppear {
        if !keys.isEmpty && !hasLease {
          PhotoAssetThumbnailStore.shared.updatePreheat(
            ownerID: owner, scopeID: scope, candidates: keys)
          hasLease = true
        }
      }
      .onChange(of: keys) { _, value in
        if value.isEmpty {
          release()
        } else {
          PhotoAssetThumbnailStore.shared.updatePreheat(
            ownerID: owner, scopeID: scope, candidates: value)
          hasLease = true
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(
          for: PhotoAssetThumbnailStore.cacheInvalidatedNotification)
      ) { _ in
        if hasLease {
          PhotoAssetThumbnailStore.shared.updatePreheat(
            ownerID: owner, scopeID: scope, candidates: keys)
        }
      }
      .onDisappear { release() }
  }
  private func release() {
    guard hasLease else { return }
    PhotoAssetThumbnailStore.shared.endPreheat(ownerID: owner, scopeID: scope)
    hasLease = false
  }
}
