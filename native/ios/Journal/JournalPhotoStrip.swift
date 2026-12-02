import SwiftUI

struct JournalPhotoStrip: View {
  let ids: [String]
  var height: CGFloat = 108
  var cornerRadius: CGFloat = 10
  var visitID: String?
  var visible: ((CGSize) -> Void)? = nil

  var body: some View {
    if !ids.isEmpty {
      GeometryReader { proxy in
        let slots = min(3, ids.count)
        let size = CGSize(
          width: (proxy.size.width - CGFloat(slots - 1) * 2) / CGFloat(slots), height: height)
        HStack(spacing: 2) {
          ForEach(ids.prefix(3), id: \.self) { id in
            if let visitID {
              NavigationLink {
                JournalVisitView(id: visitID, initialAssetID: id)
              } label: {
                PhotoThumbnail(assetID: id).frame(width: size.width, height: size.height)
                  .contentShape(.rect)
              }.buttonStyle(.plain).accessibilityLabel("Open photo")
            } else {
              PhotoThumbnail(assetID: id).frame(width: size.width, height: size.height)
                .accessibilityHidden(true)
            }
          }
        }
        .onAppear { visible?(size) }
        .onChange(of: size) { _, size in visible?(size) }
      }.frame(height: height).clipShape(.rect(cornerRadius: cornerRadius))
    }
  }
}
