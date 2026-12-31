import AVKit
import BatchAssetInfoCore
import Photos
import SwiftUI

struct PhotoGalleryView: View {
  let assetIDs: [String]
  @State private var selected: String
  private enum Media {
    case photo([PhotoFoodAnalyzer.Label])
    case loading(UUID, PHImageRequestID)
    case video(String, AVQueuePlayer, AVPlayerLooper)

    var playerID: String? {
      guard case .video(let id, _, _) = self else { return nil }
      return id
    }
  }

  @State private var media = Media.photo([])
  @State private var direction = 1
  @State private var zoomed = false
  @State private var preheatOwner = UUID()
  @Environment(PalateStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.displayScale) private var displayScale

  init(assetIDs: [String], initialID: String) {
    self.assetIDs = assetIDs
    _selected = State(initialValue: assetIDs.contains(initialID) ? initialID : assetIDs.first ?? "")
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .top) {
        Color.black.ignoresSafeArea()
        TabView(selection: $selected) {
          ForEach(assetIDs, id: \.self) { id in
            if case .video(id, let player, _) = media {
              VideoPlayer(player: player).tag(id)
            } else {
              PhotoGalleryPage(assetID: id, viewport: geometry.size, selected: id == selected) {
                zoomed = $0
              }.tag(id)
            }
          }
        }.tabViewStyle(.page(indexDisplayMode: .never))
          .simultaneousGesture(
            DragGesture().onEnded { motion in
              if !zoomed, media.playerID != selected, motion.translation.height > 120,
                abs(motion.translation.width) < 100
              {
                dismiss()
              }
            }
          )
        VStack(alignment: .leading) {
          HStack {
            if let i = assetIDs.firstIndex(of: selected) {
              Text("\(i+1) of \(assetIDs.count)").font(.caption)
            }
            Spacer()
            Button("Close gallery", systemImage: "xmark.circle.fill") { dismiss() }
              .labelStyle(.iconOnly).font(.title)
          }
          if case .photo(let labels) = media, !labels.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
              Label("Detected in this photo", systemImage: "fork.knife").font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
              LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 115), alignment: .leading)],
                alignment: .leading
              ) {
                ForEach(labels, id: \.label) { label in
                  Text("\(label.label) \(Int((label.confidence * 100).rounded()))%")
                    .font(.caption.weight(.semibold)).foregroundStyle(.yellow)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.orange.opacity(0.25), in: .capsule)
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(
              .ultraThinMaterial, in: .rect(cornerRadius: 12))
          }
        }.padding().foregroundStyle(.white)
      }
      .onChange(of: selected) { old, new in
        zoomed = false
        if let start = assetIDs.firstIndex(of: old), let end = assetIDs.firstIndex(of: new) {
          direction = end < start ? -1 : 1
        }
        preheat(size: geometry.size)
      }
      .onChange(of: assetIDs) { _, ids in
        if ids.isEmpty {
          dismiss()
        } else if !ids.contains(selected) {
          selected = ids[0]
        } else {
          preheat(size: geometry.size)
        }
      }
      .onChange(of: geometry.size, initial: true) { _, size in preheat(size: size) }
      .onReceive(NotificationCenter.default.publisher(for: PhotoAssetThumbnailStore.cacheInvalidatedNotification)) { _ in
        preheat(size: geometry.size)
      }
      .task(id: selected) {
        resetMedia()
        await loadMedia(selected)
      }
    }
    .onDisappear {
      resetMedia()
      PhotoAssetThumbnailStore.shared.endPreheat(ownerID: preheatOwner)
    }
  }

  private func preheat(size: CGSize) {
    guard let i = assetIDs.firstIndex(of: selected), assetIDs.count > 1 else {
      PhotoAssetThumbnailStore.shared.endPreheat(ownerID: preheatOwner)
      return
    }
    // A full-screen target can consume most of the preheater's pixel budget.
    // The selected image is already requested, so favor the next page in swipe order.
    let keys = [direction, -direction, 2 * direction, -2 * direction].compactMap {
      step -> PhotoAssetThumbnailRequestKey? in
      let index = i + step
      guard assetIDs.indices.contains(index) else { return nil }
      return PhotoThumbnail.key(assetIDs[index], size: size, scale: displayScale, fill: false)
    }
    PhotoAssetThumbnailStore.shared.updatePreheat(
      ownerID: preheatOwner, scopeID: "gallery", candidates: keys)
  }

  private func loadMedia(_ id: String) async {
    guard
      let row = try? await store.database.read({ db in
        try db.first("SELECT mediaType,foodLabels FROM photos WHERE id=?", [.text(id)])
      }), !Task.isCancelled, selected == id
    else { return }
    if row.string("mediaType") == "video" {
      let asset = await Task.detached(priority: .userInitiated) { () -> PHAsset? in
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
      }.value
      guard let asset, !Task.isCancelled, selected == id else { return }
      let options = PHVideoRequestOptions()
      options.isNetworkAccessAllowed = true
      let token = UUID()
      let request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
        Task { @MainActor in
          guard case .loading(token, _) = media, selected == id else { return }
          guard let item else {
            media = .photo([])
            return
          }
          let player = AVQueuePlayer()
          media = .video(id, player, AVPlayerLooper(player: player, templateItem: item))
          player.play()
        }
      }
      media = .loading(token, request)
    } else if let text = row.string("foodLabels") {
      var seen = Set<String>()
      let decoded = try? JSONDecoder().decode([PhotoFoodAnalyzer.Label].self, from: Data(text.utf8))
      media = .photo(decoded?.filter { (0...1).contains($0.confidence) && seen.insert($0.label).inserted } ?? [])
    }
  }

  private func resetMedia() {
    switch media {
    case .loading(_, let request): PHImageManager.default().cancelImageRequest(request)
    case .video(_, let player, let loop):
      player.pause()
      loop.disableLooping()
    case .photo: break
    }
    media = .photo([])
  }
}
