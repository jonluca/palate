import SwiftUI

/// Keep gesture updates local to one image, independent of the pager and media loader.
struct PhotoGalleryPage: View {
  let assetID: String
  let viewport: CGSize
  let selected: Bool

  let zoomChanged: (Bool) -> Void
  @State private var imageSize = CGSize.zero
  @State private var scale: CGFloat = 1
  @State private var offset = CGSize.zero
  @GestureState private var pinch: CGFloat = 1
  @GestureState private var translation = CGSize.zero

  var body: some View {
    let zoom = min(5, max(1, scale * pinch))
    PhotoThumbnail(
      assetID: assetID, contentMode: .fit, resolutionScale: ceil(scale), requestSize: viewport,
      onImageSize: { imageSize = $0 }
    )
    .scaleEffect(zoom)
    .offset(boundedOffset(translation, zoom: zoom))
    .clipped()
    .contentShape(.rect)
    .gesture(
      MagnifyGesture()
        .updating($pinch) { value, pinch, _ in pinch = value.magnification }
        .onEnded { value in
          scale = min(5, max(1, scale * value.magnification))
          offset = boundedOffset(.zero, zoom: scale)
        }
    )
    .gesture(scale > 1 ? pan : nil)
    .onTapGesture(count: 2) {
      scale = scale > 1 ? 1 : 2.5
      offset = .zero
    }
    .onChange(of: scale > 1) { _, zoomed in
      if selected { zoomChanged(zoomed) }
    }
    .onChange(of: viewport) { offset = boundedOffset(.zero, zoom: scale) }
    .onChange(of: selected) {
      scale = 1
      offset = .zero
    }
  }

  private var pan: some Gesture {
    DragGesture()
      .updating($translation) { drag, translation, _ in translation = drag.translation }
      .onEnded { drag in offset = boundedOffset(drag.translation, zoom: scale) }
  }

  private func boundedOffset(_ drag: CGSize, zoom: CGFloat) -> CGSize {
    guard zoom > 1, imageSize.width > 0, imageSize.height > 0 else { return .zero }
    let fit = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
    let dx = max(0, (imageSize.width * fit * zoom - viewport.width) / 2)
    let dy = max(0, (imageSize.height * fit * zoom - viewport.height) / 2)
    return CGSize(
      width: min(dx, max(-dx, offset.width + drag.width)),
      height: min(dy, max(-dy, offset.height + drag.height)))
  }
}
