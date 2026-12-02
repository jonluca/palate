import PhotosUI
import SwiftUI

struct JournalVisitPhotos: View {
  @Environment(PalateStore.self) private var store
  let visit: JournalVisit
  let ids: [String]
  let videos: [String: Double]
  let openPhoto: (String) -> Void
  @State private var gridWidth: CGFloat = 330
  @State private var selection = Set<String>()
  @State private var editing = false
  @State private var remove = false
  @State private var picker = false
  @State private var explain = false
  @State private var picked: [PhotosPickerItem] = []
  @AppStorage("hasSeenAddPhotosAlert") private var seen = false
  @State private var error: String?

  var body: some View {
    Section("Photos (\(ids.count))") {
      if !ids.isEmpty {
        ScrollView {
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3
          ) {
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
              Button {
                if editing {
                  if !selection.insert(id).inserted { selection.remove(id) }
                } else {
                  openPhoto(id)
                }
              } label: {
                Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                  PhotoThumbnail(assetID: id)
                }.clipped()
                  .overlay(alignment: .bottomTrailing) {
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
              }.buttonStyle(.plain).accessibilityLabel(
                videos[id] == nil ? "Photo \(index+1)" : "Video \(index+1)"
              )
              .contextMenu {
                Button("Select") {
                  editing = true
                  selection.insert(id)
                }
              }
            }
          }
        }.frame(height: min(CGFloat((ids.count + 2) / 3), 3.5) * ((gridWidth - 6) / 3 + 3))
          .background(
            GeometryReader { proxy in
              Color.clear.onChange(of: proxy.size.width, initial: true) { _, w in
                if w > 0 { gridWidth = w }
              }
            }
          )
          .listRowInsets(.init(top: 4, leading: 4, bottom: 4, trailing: 4))
      }
      HStack {
        Button {
          if seen { picker = true } else { explain = true }
        } label: {
          Label("Add photos", systemImage: "plus")
        }
        Spacer()
        if !ids.isEmpty {
          Button(editing ? "Done" : "Select") {
            editing.toggle()
            selection.removeAll()
          }
        }
      }.buttonStyle(.borderless)
      if editing && !selection.isEmpty {
        Button("Remove \(selection.count) from visit", role: .destructive) { remove = true }
      }
      if !ids.isEmpty { PhotoAlbumButton(assetIDs: ids, name: visit.albumName) }
    }
    .photosPicker(
      isPresented: $picker, selection: $picked, matching: .any(of: [.images, .videos]),
      photoLibrary: .shared()
    )
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      let ids = items.compactMap(\.itemIdentifier)
      picked = []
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
      "Remove selected photos from this visit?", isPresented: $remove, titleVisibility: .visible
    ) {
      Button("Remove from visit", role: .destructive) { change(ids: Array(selection), add: false) }
    } message: {
      Text("The originals stay in your photo library.")
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func change(ids: [String], add: Bool) {
    let target = visit.id
    Task {
      do {
        let count = try await store.database.write { db in
          let data = SQLValue.text(String(decoding: try JSONEncoder().encode(ids), as: UTF8.self))
          let matches = try db.rows(
            "SELECT visitId FROM photos WHERE id IN (SELECT value FROM json_each(?))", [data])
          var affected = Set(matches.compactMap { $0.string("visitId") })
          guard !matches.isEmpty else { return 0 }
          if add {
            try db.execute(
              "UPDATE photos SET visitId=? WHERE id IN (SELECT value FROM json_each(?))",
              [.text(target), data])
          } else {
            affected = []
            try db.execute(
              "UPDATE photos SET visitId=NULL WHERE visitId=? AND id IN (SELECT value FROM json_each(?))",
              [.text(target), data])
          }
          affected.insert(target)
          for id in affected {
            try db.execute(
              """
              UPDATE visits SET photoCount=p.n,foodProbable=coalesce(p.food,0),
               startTime=CASE WHEN id=? THEN coalesce(p.start,startTime) ELSE startTime END,
               endTime=CASE WHEN id=? THEN coalesce(p.end,endTime) ELSE endTime END
              FROM (SELECT count(*) n,max(foodDetected) food,min(creationTime) start,max(creationTime) end FROM photos WHERE visitId=?) p WHERE id=?
              """, [.text(target), .text(target), .text(id), .text(id)])
          }
          return matches.count
        }
        if count == 0 {
          error = "Photos must be scanned before they can be linked to a visit."
        } else {
          editing = false
          selection.removeAll()
          store.changed()
        }
      } catch { self.error = error.localizedDescription }
    }
  }
}
