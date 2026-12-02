import SwiftUI

private struct ReviewNotice: Identifiable {
  let id = UUID()
  let text: String
  let confirm: Bool?
  let visit: JournalVisit?
  let stamp: Int?
}

struct JournalReviewView: View {
  @Environment(PalateStore.self) private var store
  @Environment(JournalToastCenter.self) private var toasts
  @Environment(ReviewFeedback.self) private var feedback
  @Environment(PhotoScanCoordinator.self) private var scanner
  @AppStorage("reviewFoodFilter") private var food = "on"
  @AppStorage("reviewRestaurantMatchesFilter") private var match = "on"
  @AppStorage("reviewFiltersCollapsed") private var collapsed = true
  @AppStorage("hideUndoBar") private var hideUndo = false
  @State private var loadFailed = false
  @State private var pageFailed = false
  @State private var manifest: JournalReviewManifest?
  @State private var visits: [JournalVisit] = []
  @State private var loadedKeys = 0
  @State private var readID = 0
  @State private var keys: [JournalReviewManifest.Entry] = []
  @State private var exact: [String: JournalPlace] = [:]
  @State private var ahead = JournalPreviewWindow()
  @State private var eligibleMaps = Set<String>()
  private var exactCount: Int { exact.count }
  @State private var generation = -1
  @State private var approve = false
  @State private var pending = false
  @State private var rowActions = [String: Bool]()
  @State private var suggestions = [String: [JournalPlace]]()
  @State private var displayedRequest = [String]()
  @State private var error: String?
  @State private var visitDetail: JournalReviewRoute?
  @State private var restaurantDetail: String?
  @State private var searchVisit: JournalVisit?
  @State private var scrollTarget: String?
  private var request: [String] { [String(store.revision), food, match] }

  private var placeholder: Bool {
    !loadFailed && displayedRequest.count == 3
      && (displayedRequest[1] != food || displayedRequest[2] != match)
  }
  private var activeFilters: Int {
    let values =
      displayedRequest.count == 3 ? [displayedRequest[1], displayedRequest[2]] : [food, match]
    return values.filter { $0 == "on" }.count
  }
  private var summary: String {
    if manifest == nil {
      return loadFailed ? "Your review queue could not be loaded" : "Loading visits…"
    }
    if manifest?.entries.isEmpty == true { return "No visits pending review" }
    let count = max(0, keys.count - exactCount)
    let manual = "\(count.formatted()) \(count == 1 ? "visit needs" : "visits need") manual review"
    guard exactCount > 0 else { return manual }
    return "\(exactCount.formatted()) exact \(exactCount == 1 ? "match" : "matches") shown first"
      + (count > 0 ? ", " + manual : "")
  }

  var body: some View {
    ScrollViewReader { proxy in
      List {
        header { proxy.scrollTo("review.header", anchor: .top) }
          .id("review.header").listRowInsets(.init(top: 0, leading: 16, bottom: 12, trailing: 16))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
        ForEach(JournalIndexedRows(values: visits)) { item in
          let visit = item.value
          JournalReviewCard(
            visit: visit, guide: suggestions[visit.id] ?? [], exact: exact[visit.id],
            searchMaps: eligibleMaps.contains(visit.id),
            loadingAction: rowActions[visit.id],
            visible: { size in
              ahead = JournalPreviewWindow(
                rows: visits, after: item.index, count: visit.preview.count, size: size,
                preview: \.preview)
            }, openVisit: { visitDetail = JournalReviewRoute(visit.id) },
            openPhoto: { visitDetail = JournalReviewRoute(visit.id, asset: $0) },
            openRestaurant: { restaurantDetail = $0 },
            find: { searchVisit = visit },
            apply: { confirm, place in update(visit, confirm: confirm, place: place) }
          ).id(visit.id)
            .listRowInsets(.init(top: 0, leading: 16, bottom: 16, trailing: 16))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
        if pageFailed {
          Button("Try again") { Task { await load(append: true) } }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if loadedKeys < keys.count {
          ProgressView().frame(maxWidth: .infinity)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .task(id: loadedKeys) { await load(append: true) }
        } else if visits.isEmpty {
          empty.listRowInsets(.init(top: 0, leading: 16, bottom: 12, trailing: 16))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
      }.listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .onChange(of: exactCount) { previous, current in
          if previous > 0 && current == 0 {
            withAnimation { proxy.scrollTo("review.header", anchor: .top) }
          }
        }
        .onChange(of: scrollTarget) { _, id in
          if let id {
            withAnimation { proxy.scrollTo(id, anchor: .init(x: 0.5, y: 0.3)) }
            scrollTarget = nil
          }
        }
    }
    .safeAreaInset(edge: .top, spacing: 0) { PhotoRefreshIndicator() }
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(item: $visitDetail) {
      JournalVisitView(id: $0.id, initialAssetID: $0.asset).toolbar(.hidden, for: .tabBar)
    }
    .navigationDestination(item: $restaurantDetail) {
      JournalRestaurantView(id: $0).toolbar(.hidden, for: .tabBar)
    }
    .sheet(item: $searchVisit) { visit in
      JournalPlacePicker(
        latitude: visit.latitude, longitude: visit.longitude, calendarTitle: visit.event,
        suggested: suggestions[visit.id] ?? []
      ) { place in
        searchVisit = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        update(visit, confirm: true, place: place)
      }
    }
    .modifier(PhotoPreheatWindow(window: $ahead, scope: "journal.review"))
    .task(id: request) { await load(append: false) }
    .refreshable { await retry() }
    .alert("Approve All Exact Matches", isPresented: $approve) {
      Button("Cancel", role: .cancel) {}
      Button("Approve All") {
        let records = manifest?.exact ?? []
        run(
          message:
            "Confirmed \(records.count.formatted()) \(records.count == 1 ? "visit" : "visits").",
          removing: Set(records.map(\.id))
        ) {
          try JournalReviewManifest.approve($0, records: records)
        }
      }
    } message: {
      Text(
        "This will confirm \(exactCount.formatted()) \(exactCount == 1 ? "visit" : "visits") where the calendar event name matches a Michelin restaurant."
      )
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func header(scroll: @escaping () -> Void) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Review Visits").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
        Text(summary).font(.footnote).foregroundStyle(PalateStyle.secondaryText)
      }
      if exactCount > 1 {
        Button {
          approve = true
        } label: {
          Label(
            "Approve All Exact Matches (\(exactCount.formatted()))",
            systemImage: "checkmark.circle.fill"
          )
          .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
          .frame(maxWidth: .infinity, minHeight: 44).background(
            Color.green, in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(pending || !rowActions.isEmpty || placeholder)
      }
      if let manifest, manifest.entries.count > exactCount {
        VStack(alignment: .leading, spacing: 0) {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.2)) { collapsed.toggle() }
          } label: {
            HStack {
              Label(
                activeFilters > 0 ? "Filters (\(activeFilters))" : "Filters",
                systemImage: "line.3.horizontal.decrease")
              Spacer()
              Image(systemName: collapsed ? "chevron.down" : "chevron.up")
            }.font(.footnote).foregroundStyle(PalateStyle.muted).frame(minHeight: 44).contentShape(
              .rect)
          }.buttonStyle(.plain).accessibilityLabel("Review filters").accessibilityValue(
            collapsed ? "Collapsed" : "Expanded")
          if !collapsed {
            HStack(spacing: 8) {
              chip(
                "Food", on: displayedRequest.count == 3 ? displayedRequest[1] == "on" : food == "on"
              ) {
                scroll()
                food = food == "on" ? "off" : "on"
              }
              chip(
                "Restaurant Match",
                on: displayedRequest.count == 3 ? displayedRequest[2] == "on" : match == "on"
              ) {
                scroll()
                match = match == "on" ? "off" : "on"
              }
            }.padding(.bottom, 12).disabled(placeholder)
          }
        }.padding(.horizontal, 12).palateCard()
      }
      if loadFailed && !visits.isEmpty {
        Button("Try again to load your review queue") { Task { await retry() } }
          .font(.footnote)
      } else if placeholder {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Updating filters…").font(.footnote).foregroundStyle(PalateStyle.secondaryText)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func chip(_ label: String, on: Bool, toggle: @escaping () -> Void) -> some View {
    Button {
      UISelectionFeedbackGenerator().selectionChanged()
      toggle()
    } label: {
      Text(label).font(.footnote.weight(.semibold)).padding(.horizontal, 12).frame(minHeight: 44)
        .foregroundStyle(on ? PalateStyle.blue : PalateStyle.secondaryText)
        .background(on ? PalateStyle.blue.opacity(0.15) : PalateStyle.surface, in: .capsule)
        .overlay {
          Capsule().strokeBorder(on ? PalateStyle.blue.opacity(0.25) : PalateStyle.border)
        }
    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
  }

  @ViewBuilder private var empty: some View {
    if loadFailed {
      VStack(alignment: .leading, spacing: 12) {
        Text("Couldn’t load visits").font(.title3.weight(.semibold))
        Text("Try again to load your review queue.").foregroundStyle(PalateStyle.secondaryText)
        Button("Try again") { Task { await retry() } }.buttonStyle(.borderedProminent)
      }
    } else if manifest == nil || placeholder {
      JournalVisitSkeletonCards()
    } else if manifest?.entries.isEmpty == true {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            .frame(width: 40, height: 40).background(
              .green.opacity(0.15), in: .rect(cornerRadius: 12))
          VStack(alignment: .leading, spacing: 4) {
            Text("Review complete").font(.headline)
            Text("No more visits to review right now.").font(.footnote).foregroundStyle(
              PalateStyle.secondaryText)
          }
        }
        NavigationLink {
          PhotoScanView().toolbar(.hidden, for: .tabBar)
        } label: {
          Text("Scan for new photos").font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48).background(
              PalateStyle.blue, in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(scanner.isWorking)
      }.padding(20).palateCard()
    } else {
      VStack(alignment: .leading, spacing: 12) {
        Text("No visits match these filters").font(.title3.weight(.semibold))
        Text("Clear the filters to see all visits waiting for review.").foregroundStyle(
          PalateStyle.secondaryText)
        if activeFilters > 0 {
          Button("Clear filters") {
            food = "off"
            match = "off"
          }.buttonStyle(.borderedProminent)
        }
      }
    }
  }

  private func update(_ v: JournalVisit, confirm: Bool, place: JournalPlace?) {
    guard !confirm || place != nil else { return }
    run(
      undoVisit: v, message: place.map { "Confirmed \($0.name)" } ?? "Visit skipped",
      confirm: confirm, removing: [v.id], event: confirm ? "visit_confirmed" : "visit_rejected"
    ) {
      db in
      if confirm, let place {
        try JournalWrite.confirm(db, visitID: v.id, date: v.start, place: place)
      } else {
        try db.execute(
          "UPDATE visits SET status='rejected',updatedAt=? WHERE id=? AND status='pending'",
          [JournalWrite.now, .text(v.id)])
      }
      guard try db.rows("SELECT changes() n").first?.int("n") == 1 else {
        throw StorageError("This visit has already been reviewed.")
      }
    }
  }
  private func run(
    undoVisit: JournalVisit? = nil, message: String = "", confirm: Bool? = nil,
    removing: Set<String> = [], event: String? = nil,
    _ body: @escaping @Sendable (SQLiteConnection) throws -> Void
  ) {
    guard !pending else { return }
    if let id = undoVisit?.id, let confirm {
      guard rowActions[id] == nil else { return }
      rowActions[id] = confirm
    } else {
      guard rowActions.isEmpty else { return }
      pending = true
    }
    let previous = store.revision
    Task {
      defer {
        if let id = undoVisit?.id { rowActions.removeValue(forKey: id) } else { pending = false }
      }
      do {
        let stamp = try await store.database.write { db -> Int? in
          try body(db)
          guard let undoVisit else { return nil }
          return try db.rows("SELECT updatedAt FROM visits WHERE id=?", [.text(undoVisit.id)])
            .first?.int("updatedAt")
        }
        if undoVisit == nil {
          toasts.show(message)
        } else if !hideUndo {
          feedback.notice = ReviewNotice(
            text: message, confirm: confirm ?? true, visit: undoVisit, stamp: stamp)
        }
        let canPatch =
          !removing.isEmpty && generation == previous && store.revision == previous
          && displayedRequest == request
        store.changed()
        if canPatch, let manifest {
          self.manifest = manifest.removing(removing)
          visits.removeAll { removing.contains($0.id) }
          loadedKeys -= keys.prefix(loadedKeys).count { removing.contains($0.id) }
          keys.removeAll { removing.contains($0.id) }
          for id in removing {
            exact.removeValue(forKey: id)
            suggestions.removeValue(forKey: id)
          }
          eligibleMaps = Set(keys.lazy.filter { $0.matchedRestaurant == nil }.prefix(8).map(\.id))
          generation = store.revision
          displayedRequest = request
        }
        if let event { PalateReporting.event(event) }
      } catch {
        if undoVisit == nil {
          toasts.show("Failed to confirm visits. Please try again.", failed: true)
        } else {
          self.error = error.localizedDescription
        }
      }
    }
  }
  private func retry() async {
    await load(append: false, refresh: true)
  }

  private func load(append: Bool, refresh: Bool = false) async {
    let (key, revision, wantFood, wantMatch) = (
      request, store.revision, food == "on", match == "on"
    )
    if !append && !refresh && displayedRequest == key { return }
    if append && displayedRequest != key { return }
    if !append {
      readID += 1
      loadFailed = false
    }
    let token = readID
    do {
      let list: JournalReviewManifest
      if let manifest, generation == revision, !refresh {
        list = manifest
      } else {
        list = try await store.database.read { try JournalReviewManifest.load($0) }
      }
      let ordered =
        append
        ? keys
        : list.matching(food: wantFood, restaurant: wantMatch)
      let offset = append ? loadedKeys : 0
      let restoreIndex =
        !append ? feedback.restoredID.flatMap { id in ordered.firstIndex { $0.id == id } } : nil
      let ids = ordered.dropFirst(offset).prefix(max(64, (restoreIndex ?? -1) + 1)).map(\.id)
      let reuse = !append && !refresh && generation == revision
      let previous = reuse ? Array(visits.prefix(64)) : []
      let previousPlaces = reuse ? suggestions : [:]
      let (page, places) = try await store.database.read { db in
        try JournalReviewManifest.page(db, ids: ids, reusing: previous, suggestions: previousPlaces)
      }
      try Task.checkCancellation()
      guard token == readID, key == request, !append || loadedKeys == offset else { return }
      loadedKeys = offset + ids.count
      loadFailed = false
      pageFailed = false
      if !append {
        manifest = list
        keys = ordered
        visits = page
        suggestions = places
        displayedRequest = key
        if generation != revision || refresh {
          exact = Dictionary(
            uniqueKeysWithValues: list.entries.compactMap { entry in
              entry.exact.map { (entry.id, $0) }
            })
          generation = revision
        }
        eligibleMaps = Set(ordered.lazy.filter { $0.matchedRestaurant == nil }.prefix(8).map(\.id))
      } else {
        visits += page
        suggestions.merge(places) { _, new in new }
      }
      if let restoredVisit = feedback.restoredID, !append {
        feedback.restoredID = nil
        if page.contains(where: { $0.id == restoredVisit }) { scrollTarget = restoredVisit }
      }
    } catch {
      guard !Task.isCancelled, token == readID, request == key else { return }
      if append { pageFailed = true } else { loadFailed = true }
    }
  }
}

@MainActor @Observable private final class ReviewFeedback {
  var notice: ReviewNotice?
  var restoredID: String?
  var visibleRoots = Set<UUID>()
}

struct JournalTabRootVisibility: ViewModifier {
  @Environment(ReviewFeedback.self) private var feedback
  @State private var id = UUID()
  func body(content: Content) -> some View {
    content
      .onAppear { feedback.visibleRoots.insert(id) }
      .onDisappear { feedback.visibleRoots.remove(id) }
  }
}

@MainActor @Observable final class JournalToastCenter {
  struct Message: Identifiable {
    let id = UUID()
    let text: String
    let failed: Bool
  }
  private(set) var message: Message?
  func show(_ text: String, failed: Bool = false) {
    UINotificationFeedbackGenerator().notificationOccurred(failed ? .error : .success)
    message = Message(text: text, failed: failed)
  }
  func dismiss() { message = nil }
}

/// The scene owns the action so switching tabs or pushing a detail preserves the five-second undo.
struct JournalReviewFeedbackOverlay: ViewModifier {
  @Environment(PalateStore.self) private var store
  @State private var feedback = ReviewFeedback()
  @State private var toasts = JournalToastCenter()
  @State private var error: String?
  @AppStorage("hideUndoBar") private var hidden = false

  func body(content: Content) -> some View {
    content.environment(feedback).environment(toasts)
      .overlay(alignment: .top) {
        if let message = toasts.message {
          Label(
            message.text,
            systemImage: message.failed ? "xmark.circle.fill" : "checkmark.circle.fill"
          )
          .font(.subheadline.weight(.semibold)).padding(.vertical, 10).padding(.horizontal, 16)
          .background(.regularMaterial, in: .capsule).shadow(radius: 4).padding(.top, 8)
          .allowsHitTesting(false)
        }
      }
      .task(id: toasts.message?.id) {
        guard toasts.message != nil else { return }
        do {
          try await Task.sleep(for: .seconds(3))
          toasts.dismiss()
        } catch {}
      }
      .overlay(alignment: .bottom) {
        if let notice = feedback.notice {
          ReviewNoticeBanner(notice: notice, dismiss: { feedback.notice = nil }) {
            restore(notice)
          }.padding(.bottom, feedback.visibleRoots.isEmpty ? 0 : 57).id(notice.id)
        }
      }
      .task(id: feedback.notice?.id) {
        guard feedback.notice != nil else { return }
        do {
          try await Task.sleep(for: .seconds(5))
          feedback.notice = nil
        } catch {}
      }
      .onChange(of: hidden) { _, value in
        if value && feedback.notice?.visit != nil { feedback.notice = nil }
      }
      .modifier(JournalErrorModifier(message: $error))
  }

  private func restore(_ notice: ReviewNotice) {
    guard feedback.notice?.id == notice.id, let visit = notice.visit, let stamp = notice.stamp
    else { return }
    feedback.notice = nil
    Task {
      do {
        try await store.database.write { db in
          try db.execute(
            "UPDATE visits SET status='pending',updatedAt=? WHERE id=? AND updatedAt=?",
            [JournalWrite.now, .text(visit.id), .integer(Int64(stamp))])
          guard try db.rows("SELECT changes() n").first?.int("n") == 1 else {
            throw StorageError("This visit has changed since the review action.")
          }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        feedback.restoredID = visit.id
        store.changed()
      } catch { self.error = error.localizedDescription }
    }
  }
}

private struct ReviewNoticeBanner: View {
  let notice: ReviewNotice
  let dismiss: () -> Void
  let undo: () -> Void
  @State private var progress: CGFloat = 1
  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { bounds in
        Rectangle().fill(PalateStyle.blue.opacity(0.4)).frame(width: bounds.size.width * progress)
      }
      .frame(height: 3)
      HStack(spacing: 10) {
        let confirm = notice.confirm == true
        Image(systemName: confirm ? "checkmark.circle.fill" : "xmark.circle.fill")
          .foregroundStyle(confirm ? Color.green : .red)
        Text(notice.text).font(.subheadline).lineLimit(2)
        Spacer(minLength: 0)
        if notice.visit != nil {
          Button("Undo", action: undo).font(.subheadline.bold()).buttonStyle(.borderedProminent)
            .tint(PalateStyle.blue)
        }
      }.padding(.horizontal, 16).padding(.vertical, 10)
    }.palateCard().shadow(radius: 8).padding(12).id(notice.id)
      .accessibilityAction(named: "Dismiss", dismiss)
      .gesture(
        DragGesture(minimumDistance: 12).onEnded { if $0.translation.height > 28 { dismiss() } }
      )
      .onChange(of: notice.id, initial: true) { _, _ in
        progress = 1
        withAnimation(.linear(duration: 5)) { progress = 0 }
      }
  }
}

struct JournalVisitSkeletonCards: View {
  var count = 3
  var body: some View {
    VStack(spacing: 16) {
      ForEach(0..<count, id: \.self) { _ in
        VStack(spacing: 0) {
          Rectangle().fill(PalateStyle.surface).frame(height: 112)
          VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 8) {
                bar(18, fraction: 0.6)
                bar(14, fraction: 0.4)
              }
              Capsule().fill(PalateStyle.surface).frame(width: 70, height: 20)
            }
            HStack {
              bar(14, fraction: 0.3)
              Spacer()
              ForEach(0..<2, id: \.self) { _ in
                Circle().fill(PalateStyle.surface).frame(width: 36, height: 36)
              }
            }
          }.padding(16)
        }.palateCard()
      }
    }.accessibilityElement(children: .ignore).accessibilityLabel("Loading visits")
  }

  private func bar(_ height: CGFloat, fraction: CGFloat) -> some View {
    GeometryReader { proxy in
      RoundedRectangle(cornerRadius: 4).fill(PalateStyle.surface).frame(
        width: proxy.size.width * fraction)
    }.frame(height: height)
  }
}
