import BatchAssetInfoCore
import SwiftUI

struct PhotoPreheatWindow: ViewModifier {
  let window: JournalPreviewWindow
  let scope: String
  @Environment(\.displayScale) private var scale

  func body(content: Content) -> some View {
    content
      .onChange(of: scale, initial: true) { window.appear(scope: scope, scale: scale) }
      .onReceive(
        NotificationCenter.default.publisher(
          for: PhotoAssetThumbnailStore.cacheInvalidatedNotification)
      ) { _ in
        window.refresh()
      }
      .onDisappear { window.disappear() }
  }
}
