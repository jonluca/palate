import SwiftUI

struct JournalPhotoStrip: View {
  let ids: [String]
  var height: CGFloat = 108
  var cornerRadius: CGFloat = 10
  var spacing: CGFloat = 2
  var maximumPhotos = 3
  var minimumThumbnailWidth: CGFloat? = nil
  /// Duration in seconds. A negative value identifies a video with unknown duration.
  var videos: [String: Double] = [:]
  var visitID: String?
  var openPhoto: ((String) -> Void)? = nil
  var visible: ((CGSize) -> Void)? = nil

  var body: some View {
    if !ids.isEmpty && maximumPhotos > 0 {
      GeometryReader { proxy in
        let stripSize = CGSize(width: proxy.size.width, height: height)
        let visibleCount =
          minimumThumbnailWidth.map { max(2, Int(stripSize.width / $0)) } ?? maximumPhotos
        let slots = min(visibleCount, maximumPhotos, ids.count)
        let size = CGSize(
          width: max(0, stripSize.width - CGFloat(slots - 1) * spacing) / CGFloat(slots),
          height: height)
        HStack(spacing: spacing) {
          ForEach(ids.prefix(slots), id: \.self) { id in
            if let openPhoto {
              Button {
                openPhoto(id)
              } label: {
                tile(id, size: size).contentShape(.rect)
              }
              .buttonStyle(.plain).accessibilityLabel(
                videos[id] == nil ? "Open photo" : "Open video")
            } else if let visitID {
              NavigationLink {
                JournalVisitView(id: visitID, initialAssetID: id)
              } label: {
                tile(id, size: size)
                  .contentShape(.rect)
              }.buttonStyle(.plain).accessibilityLabel(
                videos[id] == nil ? "Open photo" : "Open video")
            } else {
              tile(id, size: size)
                .accessibilityHidden(true)
            }
          }
        }
        .onAppear { visible?(stripSize) }
        .onChange(of: stripSize) { _, next in visible?(next) }
      }.frame(height: height).clipShape(.rect(cornerRadius: cornerRadius))
    }
  }

  private func tile(_ id: String, size: CGSize) -> some View {
    PhotoThumbnail(assetID: id, requestSize: size).frame(width: size.width, height: size.height)
      .overlay(alignment: .bottomLeading) {
        if let duration = videos[id] {
          HStack(spacing: 3) {
            Image(systemName: "play.fill")
            if duration >= 0 {
              Text(
                Duration.seconds(duration.rounded(.down)).formatted(.time(pattern: .minuteSecond)))
            }
          }.font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2).background(
              .black.opacity(0.65), in: .rect(cornerRadius: 4)
            )
            .padding(7).allowsHitTesting(false)
        }
      }
  }
}
