import AVKit
import BatchAssetInfoCore
import Photos
import SwiftUI

struct PhotoGalleryView: View {
  let assetIDs: [String]
  @State private var selected: String
  @State private var player: AVPlayer?
  @State private var loop: AVPlayerLooper?
  @State private var playerID: String?
  @State private var videoRequest: PHImageRequestID?
  @State private var generation = UUID()
  @State private var labels: [PhotoFoodAnalyzer.Label] = []
  @State private var magnification: CGFloat = 1
  @State private var committedScale: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var originalOffset: CGSize = .zero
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
            if let player, playerID == id {
              VideoPlayer(player: player).tag(id)
            } else {
              PhotoThumbnail(
                assetID: id, contentMode: .fit,
                resolutionScale: id == selected ? ceil(committedScale) : 1
              )
              .contentShape(.rect)
              .scaleEffect(id == selected ? magnification : 1)
              .offset(id == selected ? offset : .zero)
              .gesture(
                MagnifyGesture()
                  .onChanged { magnification = min(5, max(1, committedScale * $0.magnification)) }
                  .onEnded { _ in
                    committedScale = magnification
                    if magnification == 1 {
                      offset = .zero
                      originalOffset = .zero
                    }
                  }
              )
              .simultaneousGesture(id == selected && magnification > 1 ? pan : nil)
              .onTapGesture(count: 2) {
                magnification = magnification > 1 ? 1 : 2.5
                committedScale = magnification
                offset = .zero
                originalOffset = .zero
              }.tag(id)
            }
          }
        }.tabViewStyle(.page(indexDisplayMode: .never))
          .simultaneousGesture(
            DragGesture().onEnded { motion in
              if magnification == 1 && playerID != selected && motion.translation.height > 120
                && abs(motion.translation.width) < 100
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
            Button {
              dismiss()
            } label: {
              Image(systemName: "xmark.circle.fill").font(.title)
            }
            .accessibilityLabel("Close gallery")
          }
          if !labels.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
              Label("Detected in this photo", systemImage: "fork.knife").font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
              LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 115), alignment: .leading)],
                alignment: .leading
              ) {
                ForEach(labels, id: \.label) { label in
                  Text("\(label.label) \(Int((label.confidence*100).rounded()))%").font(
                    .caption.weight(.semibold)
                  ).foregroundStyle(.yellow).padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.orange.opacity(0.25), in: .capsule)
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(
              .ultraThinMaterial, in: .rect(cornerRadius: 12))
          }
        }.padding().foregroundStyle(.white)
      }
      .onChange(of: geometry.size) { _, size in preheat(size: size) }
      .onReceive(
        NotificationCenter.default.publisher(
          for: PhotoAssetThumbnailStore.cacheInvalidatedNotification)
      ) { _ in
        preheat(size: geometry.size)
      }
      .task(id: selected) {
        committedScale = 1
        magnification = 1
        offset = .zero
        originalOffset = .zero
        stopVideo()
        labels = []
        preheat(size: geometry.size)
        await loadMedia(selected)
      }
    }
    .onDisappear {
      stopVideo()
      PhotoAssetThumbnailStore.shared.endPreheat(ownerID: preheatOwner)
    }
  }

  private var pan: some Gesture {
    DragGesture().onChanged { value in
      offset = CGSize(
        width: originalOffset.width + value.translation.width,
        height: originalOffset.height + value.translation.height)
    }.onEnded { _ in originalOffset = offset }
  }

  private func preheat(size: CGSize) {
    guard let i = assetIDs.firstIndex(of: selected) else { return }
    let window = assetIDs[max(0, i - 2)..<min(assetIDs.count, i + 3)]
    let keys = window.compactMap {
      PhotoThumbnail.key($0, size: size, scale: displayScale, fill: false)
    }
    PhotoAssetThumbnailStore.shared.updatePreheat(
      ownerID: preheatOwner, scopeID: "gallery", candidates: keys)
  }

  private func loadMedia(_ id: String) async {
    guard
      let row = try? await store.database.read({ db in
        try db.rows("SELECT mediaType,foodLabels FROM photos WHERE id=?", [.text(id)]).first
      }), !Task.isCancelled
    else { return }
    if row.string("mediaType") == "video" {
      let asset = await Task.detached(priority: .userInitiated) {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
      }.value
      guard let asset, !Task.isCancelled else { return }
      let options = PHVideoRequestOptions()
      options.isNetworkAccessAllowed = true
      let token = generation
      videoRequest = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) {
        item, _ in
        Task { @MainActor in
          guard let item, generation == token, selected == id else { return }
          videoRequest = nil
          playerID = id
          let playback = AVQueuePlayer()
          loop = AVPlayerLooper(player: playback, templateItem: item)
          player = playback
          playback.play()
        }
      }
    } else if let text = row.string("foodLabels") {
      labels =
        (try? JSONDecoder().decode([PhotoFoodAnalyzer.Label].self, from: Data(text.utf8))) ?? []
    }
  }

  private func stopVideo() {
    generation = UUID()
    if let videoRequest { PHImageManager.default().cancelImageRequest(videoRequest) }
    videoRequest = nil
    player?.pause()
    loop?.disableLooping()
    loop = nil
    player = nil
    playerID = nil
  }
}
