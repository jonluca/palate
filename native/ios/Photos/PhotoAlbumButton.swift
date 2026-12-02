import Photos
import SwiftUI

struct PhotoAlbumButton: View {
  let assetIDs: [String]
  let name: String
  @State private var message: String?
  @State private var working = false
  @State private var confirm = false

  var body: some View {
    Button {
      confirm = true
    } label: {
      Label(working ? "Creating..." : "Create Album", systemImage: "rectangle.stack.badge.plus")
    }
    .disabled(working || assetIDs.isEmpty)
    .confirmationDialog("Create Album", isPresented: $confirm, titleVisibility: .visible) {
      Button("Create Album") {
        working = true
        Task {
          defer { working = false }
          do {
            let count = try await Self.save(assetIDs: assetIDs, name: name)
            message = "\(count.formatted()) items saved to \(name)."
          } catch { message = error.localizedDescription }
        }
      }
    } message: {
      Text("Create a Photos album named “\(name)” with \(assetIDs.count.formatted()) items?")
    }
    .alert(
      "Photo Album",
      isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) {
      Button("Done") { message = nil }
    } message: {
      Text(message ?? "")
    }
  }

  nonisolated private static func save(assetIDs: [String], name: String) async throws -> Int {
    let auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    guard auth == .limited || auth == .authorized else { throw PhotoScanError.permission }
    let ids = Set(assetIDs)
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
    guard assets.count == ids.count else { throw PhotoScanError.missingAssets }
    let opts = PHFetchOptions()
    opts.predicate = NSPredicate(format: "title == %@", name)
    let album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: opts)
      .firstObject
    if let album, !album.canPerform(.addContent) { throw PhotoScanError.albumUnavailable }
    try await PHPhotoLibrary.shared().performChanges {
      if let album {
        PHAssetCollectionChangeRequest(for: album)?.addAssets(assets)
      } else {
        PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name).addAssets(
          assets)
      }
    }
    return ids.count
  }
}
