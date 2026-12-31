import PhotosUI
import SwiftUI

struct JournalVisitPhotos: View {
  @Environment(PalateStore.self) private var store
  let visit: JournalVisit
  let ids: [String]
  let videos: [String: Double]
  let feedback: (String) -> Void
  let openPhoto: (String) -> Void
  @State private var gridWidth: CGFloat = 330
  @State private var selection: Set<String>?
  @State private var busy = false
  @State private var remove = false
  @State private var picker = false
  @State private var explain = false
  @State private var picked: [PhotosPickerItem] = []
  @AppStorage("hasSeenAddPhotosAlert") private var seen = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("Photos (\(ids.count))").textCase(.uppercase).font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
      PalateWrapLayout {
        if let selection {
          Button("Cancel") { self.selection = nil }
          Button("Remove (\(selection.count))", role: .destructive) { remove = true }
            .disabled(selection.isEmpty)
            .confirmationDialog("Remove Photos", isPresented: $remove, titleVisibility: .visible) {
              Button("Remove", role: .destructive) { change(.remove(selection)) }
            } message: {
              let photos = JournalStats.countLabel(selection.count, "photo", "photos")
              Text("Remove \(photos) from this visit? The photos will remain in your library.")
            }
        } else {
          if !ids.isEmpty {
            Button("Select", systemImage: "checkmark.circle") { selection = [] }
              .accessibilityLabel("Select photos to remove from this visit").tint(.gray)
            PhotoAlbumButton(assetIDs: ids, name: visit.albumName).tint(.purple)
          }
          Button("Add Photos", systemImage: "plus") {
            if seen { picker = true } else { explain = true }
          }.confirmationDialog("Add photos to this visit?", isPresented: $explain, titleVisibility: .visible) {
            Button("Select photos") {
              seen = true
              picker = true
            }
          } message: { Text("Selected photos already linked to another visit will move here.") }
        }
      }.buttonStyle(.bordered).font(.footnote)
      if !ids.isEmpty {
        Group {
          if ids.count <= 9 {
            grid
          } else {
            ScrollView { grid }
              .frame(height: 3.5 * ((gridWidth - 12) / 3 + 6))
              .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width > 0 { gridWidth = width }
              }
          }
        }.padding(6).palateCard()
      }
      if selection != nil {
        Text("Tap photos to select, then remove them from this visit").font(.caption2)
          .foregroundStyle(.secondary).frame(maxWidth: .infinity)
      }
    }.disabled(busy)
    .photosPicker(
      isPresented: $picker, selection: $picked, selectionBehavior: .ordered,
      matching: .any(of: [.images, .videos]), photoLibrary: .shared()
    )
    .onChange(of: ids) { _, current in
      selection = current.isEmpty ? nil : selection?.intersection(current)
    }
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      let assets = items.compactMap(\.itemIdentifier)
      guard !assets.isEmpty else {
        error = "Selected photos don't have asset IDs. Only photos from your camera roll can be added."
        return
      }
      change(.add(Set(assets)))
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private var grid: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
      ForEach(ids.indices, id: \.self) { index in
        let id = ids[index]
        let selected = selection?.contains(id)
        Color.clear.aspectRatio(1, contentMode: .fit).overlay { PhotoThumbnail(assetID: id) }
          .clipShape(.rect(cornerRadius: 8)).opacity(selected == false ? 0.5 : 1)
          .overlay(alignment: .bottomLeading) {
            if let seconds = videos[id] {
              JournalPhotoStrip.videoLabel(seconds).padding(3).background(.black.opacity(0.6), in: .capsule)
            }
          }
          .overlay(alignment: .topTrailing) {
            if let selected {
              Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .symbolRenderingMode(.palette).foregroundStyle(.white, .blue).shadow(radius: 2)
            }
          }
          .contentShape(.rect)
          .gesture(LongPressGesture(minimumDuration: 0.3).exclusively(before: TapGesture()).onEnded {
            switch $0 {
            case .first: select(id)
            case .second: tapPhoto(id)
            }
          })
          .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
          .accessibilityLabel(videos[id] == nil ? "Photo \(index + 1)" : "Video \(index + 1)")
          .accessibilityAction { tapPhoto(id) }
          .accessibilityAction(named: "Select") { select(id) }
      }
    }
  }

  private func select(_ id: String) { selection = (selection ?? []).union([id]) }

  private func tapPhoto(_ id: String) {
    if selection == nil { openPhoto(id) } else { selection?.formSymmetricDifference([id]) }
  }

  private func change(_ edit: JournalWrite.PhotoEdit) {
    guard !busy else { return }
    busy = true
    let target = visit.id
    Task {
      defer { busy = false }
      do {
        let result = try await store.database.write {
          try JournalWrite.changePhotos($0, visit: target, edit: edit)
        }
        switch result {
        case .alreadyLinked:
          feedback("The selected photos are already in this visit.")
          return
        case .removed(let count):
          feedback("Removed \(JournalStats.countLabel(count, "photo", "photos")) from this visit")
        case .added(let count, let sourceCount):
          let sources = JournalStats.countLabel(sourceCount, "other visit", "other visits")
          let detail = sourceCount == 0 ? "to this visit" : "(moved from \(sources))"
          feedback("Added \(JournalStats.countLabel(count, "photo", "photos")) \(detail)")
        }
        selection = nil
        store.changed()
      } catch { self.error = error.localizedDescription }
    }
  }
}
