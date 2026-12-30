import Foundation

struct PhotoAssetThumbnailSubscriber: Sendable {
  let id: UUID
  let token: PhotoAssetThumbnailRequestToken
  let deliver: @Sendable (PhotoAssetThumbnailEvent) -> Void
}
