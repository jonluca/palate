import BatchAssetInfoCore
import SwiftUI

struct PhotoPreheatWindow: ViewModifier {
  let window: JournalPreviewWindow
  let scope: String
  @Environment(\.displayScale) private var scale

  func body(content: Content) -> some View {
    content
      .onAppear { window.appear(scope: scope, scale: scale) }
      .onChange(of: scale) { window.appear(scope: scope, scale: scale) }
      .onReceive(
        NotificationCenter.default.publisher(
          for: PhotoAssetThumbnailStore.cacheInvalidatedNotification)
      ) { _ in
        window.refresh()
      }
      .onDisappear { window.disappear() }
  }
}
