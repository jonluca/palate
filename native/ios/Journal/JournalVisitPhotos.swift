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
  @State private var selection = Set<String>()
  @State private var editing = false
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
      PalateWrapLayout(spacing: 8) {
        if editing {
          Button("Cancel") {
            editing = false
            selection = []
          }
          Button("Remove (\(selection.count))", role: .destructive) { remove = true }.disabled(
            selection.isEmpty)
        } else {
          if !ids.isEmpty {
            Button {
              editing = true
            } label: {
              Label("Select", systemImage: "checkmark.circle")
            }.accessibilityLabel("Select photos to remove from this visit").tint(.gray)
            PhotoAlbumButton(assetIDs: ids, name: visit.albumName).tint(.purple)
          }
          Button {
            if seen { picker = true } else { explain = true }
          } label: {
            Label("Add Photos", systemImage: "plus")
          }
        }
      }.buttonStyle(.bordered).controlSize(.regular).font(.footnote).disabled(busy)
      if !ids.isEmpty {
        Group {
          if ids.count <= 9 {
            grid
          } else {
            ScrollView { grid }
              .frame(height: 3.5 * ((gridWidth - 12) / 3 + 6))
              .onGeometryChange(for: CGFloat.self) {
                $0.size.width
              } action: { width in
                if width > 0 { gridWidth = width }
              }
          }
        }.padding(6).palateCard()
      }
      if editing {
        Text("Tap photos to select, then remove them from this visit").font(.caption2)
          .foregroundStyle(.secondary).frame(maxWidth: .infinity)
      }
    }
    .photosPicker(
      isPresented: $picker, selection: $picked, selectionBehavior: .ordered,
      matching: .any(of: [.images, .videos]),
      photoLibrary: .shared()
    )
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      let ids = items.compactMap(\.itemIdentifier)
      picked = []
      guard !ids.isEmpty else {
        error =
          "Selected photos don't have asset IDs. Only photos from your camera roll can be added."
        return
      }
      change(ids: ids, add: true)
    }
    .confirmationDialog(
      "Add photos to this visit?", isPresented: $explain, titleVisibility: .visible
    ) {
      Button("Select photos") {
        seen = true
        picker = true
      }
    } message: {
      Text("Selected photos already linked to another visit will move here.")
    }
    .confirmationDialog(
      "Remove Photos", isPresented: $remove, titleVisibility: .visible
    ) {
      Button("Remove", role: .destructive) { change(ids: Array(selection), add: false) }
    } message: {
      Text(
        "Remove \(selection.count) photo\(selection.count == 1 ? "" : "s") from this visit? The photos will remain in your library."
      )
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private var grid: some View {
    LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6
    ) {
      ForEach(ids.indices, id: \.self) { index in
        let id = ids[index]
        Color.clear.aspectRatio(1, contentMode: .fit).overlay {
          PhotoThumbnail(assetID: id)
        }.clipShape(.rect(cornerRadius: 8)).opacity(
          editing && !selection.contains(id) ? 0.5 : 1
        )
        .overlay(alignment: .bottomLeading) {
          if let seconds = videos[id] {
            Label(
              Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)),
              systemImage: "play.fill"
            ).font(.caption2.bold()).foregroundStyle(.white).padding(3).background(
              .black.opacity(0.6), in: .capsule)
          }
        }
        .overlay(alignment: .topTrailing) {
          if editing {
            Image(systemName: selection.contains(id) ? "checkmark.circle.fill" : "circle")
              .symbolRenderingMode(.palette).foregroundStyle(.white, .blue).shadow(
                radius: 2)
          }
        }
        .contentShape(.rect)
        .gesture(
          LongPressGesture(minimumDuration: 0.3).exclusively(before: TapGesture()).onEnded {
            gesture in
            guard !busy else { return }
            switch gesture {
            case .first:
              editing = true
              selection.insert(id)
            case .second: tapPhoto(id)
            }
          }
        )
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
        .accessibilityLabel(videos[id] == nil ? "Photo \(index+1)" : "Video \(index+1)")
        .accessibilityAction { tapPhoto(id) }
        .accessibilityAction(named: "Select") {
          editing = true
          selection.insert(id)
        }
      }
    }
  }

  private func tapPhoto(_ id: String) {
    if editing { if !selection.insert(id).inserted { selection.remove(id) } } else { openPhoto(id) }
  }

  private func change(ids: [String], add: Bool) {
    guard !busy else { return }
    busy = true
    let target = visit.id
    Task {
      defer { busy = false }
      do {
        let result = try await store.database.write { db in
          try JournalWrite.changePhotos(db, visit: target, ids: ids, add: add)
        }
        switch result {
        case .alreadyLinked:
          feedback(
            ids.count == 1
              ? "This photo is already in this visit." : "These photos are already in this visit.")
        case .unavailable:
          error =
            add
            ? "Photos must be scanned before they can be linked to a visit."
            : "These photos are no longer linked to this visit."
        case .changed(let count, let sourceCount):
          let photos = "\(count.formatted()) photo\(count == 1 ? "" : "s")"
          if !add {
            feedback("Removed \(photos) from this visit")
          } else if sourceCount > 0 {
            feedback(
              "Added \(photos) (moved from \(sourceCount) other visit\(sourceCount == 1 ? "" : "s"))"
            )
          } else {
            feedback("Added \(photos) to this visit")
          }
          editing = false
          selection.removeAll()
          store.changed()
        }
      } catch { self.error = error.localizedDescription }
    }
  }
}
